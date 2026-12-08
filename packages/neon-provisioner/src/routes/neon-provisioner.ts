import { Hono } from "hono";
import type { Bindings } from "../types.js";
import { migrate } from "../migrate.js";
import {
  findProjectByName,
  createProject,
  getProjectConnectionUri,
  listProjectJwks,
  addProjectJwks,
  listRoles,
  deleteRole,
  listBranches,
  listDatabases,
  createDataApi,
} from "../neon-api.js";
import { resolveNeonApiKey } from "../neon-org.js";
import { errorMessage, logFailure } from "../errors.js";
import { checkJwksUrl } from "../jwks-check.js";
import { Pool } from "@neondatabase/serverless";

const ROUTE = "/neon-provisioner";

const route = new Hono<{ Bindings: Bindings }>();

/**
 * POST /neon-provisioner
 *
 * Full Neon provisioning workflow:
 *   1. Check if project exists by name (every page of the list), create if not
 *   2. Check/create JWKS entry
 *   3. Run _core migrations using the project's connection URI
 *   4. Get branch_id for "main" branch
 *   5. Get database_name from databases list
 *   6. Create data API with external auth
 *
 * Accepts JSON body:
 *   - project_name: string  (required)
 *   - jwks_url: string      (required)
 *   - jwt_audience: string  (required)
 *   - region_id: string     (required)
 *   - modules: string[]     (optional, defaults to ["_core"])
 *   - neon_org_id: string   (required, "free" | "paid" — selects NEON_API_KEY_<ALIAS>)
 *
 * Returns JSON with project_id and connection on success. A failure returns
 * 500 with `error`, the `step` that failed, `project_id` and `project_created`
 * (a project this call created stays behind), and `ray_id`, which finds the
 * request's log lines in Workers Logs.
 */
route.post("/", async (c) => {
  const rayId = c.req.header("cf-ray");

  let body: {
    project_name?: string;
    jwks_url?: string;
    jwt_audience?: string;
    region_id?: string;
    modules?: string[];
    name?: string;
    neon_org_id?: string;
  };

  try {
    body = await c.req.json();
  } catch {
    console.warn({ message: `${ROUTE} rejected: invalid JSON body`, route: ROUTE, ray_id: rayId });
    return c.json({ success: false, error: "Invalid JSON body" }, 400);
  }

  const { project_name, jwks_url, jwt_audience, region_id, name } = body;
  const modules = body.modules && body.modules.length > 0 ? body.modules : ["_core"];
  const requestContext = {
    route: ROUTE,
    ray_id: rayId,
    project_name,
    neon_org_id: body.neon_org_id,
    region_id,
    modules,
  };

  if (!project_name || !jwks_url || !jwt_audience || !region_id) {
    const error = "project_name, jwks_url, jwt_audience, and region_id are all required";
    console.warn({ message: `${ROUTE} rejected: ${error}`, ...requestContext });
    return c.json({ success: false, error }, 400);
  }

  const keyResult = resolveNeonApiKey(c.env, body.neon_org_id);

  if (!keyResult.ok) {
    const log = keyResult.status >= 500 ? console.error : console.warn;
    log({ message: `${ROUTE} rejected: ${keyResult.error}`, ...requestContext });
    return c.json({ success: false, error: keyResult.error }, keyResult.status);
  }

  const apiOptions = { apiKey: keyResult.apiKey };

  // What a failure reports: the step that was running, and what the run had
  // done by then. A project created before the failure is not removed; a
  // retry finds it by name and continues on it.
  const started = Date.now();
  let step = "";
  let projectId: string | undefined;
  let projectCreated = false;
  const enterStep = (next: string) => {
    step = next;
    console.log({
      message: `${ROUTE}: ${next}`,
      route: ROUTE,
      ray_id: rayId,
      step: next,
      project_name,
      project_id: projectId,
      elapsed_ms: Date.now() - started,
    });
  };

  try {
    // Step 0: The JWKS URL must answer with a key set before anything is
    // created: a broken URL then leaves no project behind.
    enterStep("check JWKS URL");
    const jwksCheck = await checkJwksUrl(jwks_url);
    console.log({
      message: `${ROUTE}: JWKS URL answered`,
      route: ROUTE,
      ray_id: rayId,
      jwks_url,
      jwks_check: jwksCheck,
    });

    // Step 1: Check if project already exists, create if not
    let connection: Record<string, unknown>;

    enterStep("find project");
    const existingProject = await findProjectByName(project_name, apiOptions);

    if (existingProject) {
      projectId = existingProject.id as string;

      // Discover the database name, then get connection URI
      enterStep("read existing project");
      const existingBranches = await listBranches(projectId, apiOptions);
      const existingMainBranch = existingBranches.find(
        (b: Record<string, unknown>) => b.name === "main",
      );
      if (!existingMainBranch) {
        throw new Error("Could not find 'main' branch on existing project");
      }
      const existingDatabases = await listDatabases(projectId, existingMainBranch.id as string, apiOptions);
      if (!existingDatabases || existingDatabases.length === 0) {
        throw new Error("No databases found on existing project's main branch");
      }
      const existingDbName = existingDatabases[0].name as string;
      const existingBranchId = existingMainBranch.id as string;

      const existingRoles = await listRoles(projectId, existingBranchId, apiOptions);
      if (!existingRoles || existingRoles.length === 0) {
        throw new Error("No roles found on existing project's main branch");
      }
      const existingRoleName = existingRoles[0].name as string;

      const connDetails = await getProjectConnectionUri(projectId, existingDbName, existingRoleName, apiOptions);
      connection = connDetails;
    } else {
      enterStep("create project");
      const createResult = await createProject(project_name, region_id, apiOptions);

      const project = createResult.project as Record<string, unknown>;
      projectId = project.id as string;
      projectCreated = true;

      const connectionUris = createResult.connection_uris as Array<Record<string, unknown>>;

      if (!connectionUris || connectionUris.length === 0) {
        throw new Error("No connection URIs returned from project creation");
      }

      connection = connectionUris[0];
    }

    // Step 2: Check if JWKS URL already exists, create if not
    enterStep("add JWKS");
    const existingJwks = await listProjectJwks(projectId, apiOptions);
    const jwksExists = existingJwks.some(
      (j: Record<string, unknown>) => j.jwks_url === jwks_url,
    );

    if (!jwksExists) {
      try {
        await addProjectJwks(projectId, jwks_url, jwt_audience, apiOptions);
      } catch (error) {
        // Neon fetches the URL from its own network. Said next to Neon's
        // error, the check's result tells a URL that is down from a path
        // that Neon alone cannot take.
        throw new Error(
          `${errorMessage(error)} (the JWKS URL answered this worker ` +
            `${Math.round((Date.now() - started) / 1000)} s earlier: HTTP ${jwksCheck.status}, ` +
            `${jwksCheck.keys} key(s), ${jwksCheck.ms} ms)`,
          { cause: error },
        );
      }
    }

    // Step 3: Get branch_id for "main" branch
    enterStep("find main branch");
    const branches = await listBranches(projectId, apiOptions);
    const mainBranch = branches.find(
      (b: Record<string, unknown>) => b.name === "main",
    );

    if (!mainBranch) {
      throw new Error("Could not find 'main' branch");
    }

    const branchId = mainBranch.id as string;

    // Step 4: Get database_name from databases list
    const databases = await listDatabases(projectId, branchId, apiOptions);

    if (!databases || databases.length === 0) {
      throw new Error("No databases found on main branch");
    }

    const databaseName = databases[0].name as string;

    // Step 5: Delete existing authenticator role if present, then create data API
    enterStep("delete Data API roles");
    const roles = await listRoles(projectId, branchId, apiOptions);
    for (const name of ["authenticator", "authenticated", "anonymous"]) {
      if (roles.some((r: Record<string, unknown>) => r.name === name)) {
        await deleteRole(projectId, branchId, name, apiOptions);
      }
    }

    await new Promise((resolve) => setTimeout(resolve, 2000));
    const roles2 = await listRoles(projectId, branchId, apiOptions);
    for (const name of ["authenticator", "authenticated", "anonymous"]) {
      if (roles2.some((r: Record<string, unknown>) => r.name === name)) {
        console.error(`Role still exists after deletion: ${name}`);
        await deleteRole(projectId, branchId, name, apiOptions);
      }
    }

    enterStep("create Data API");
    const dataApiResult = await createDataApi(
      projectId,
      branchId,
      databaseName,
      jwks_url,
      jwt_audience,
      apiOptions,
    );

    // Step 6: Run migrations using the connection URI (defaults to _core only)
    enterStep("migrate");
    const connectionUri = (connection.connection_uri ?? connection.uri) as string;
    await migrate(connectionUri, modules, { verbose: true });

    // Step 7: Save jwt_aud to _settings so PostgREST can verify token audience
    enterStep("save settings");
    const pool = new Pool({ connectionString: connectionUri });
    try {
      await pool.query(
        `INSERT INTO _settings (name, value) VALUES ('jwt_aud', $1)
         ON CONFLICT (name) DO UPDATE SET value = $1`,
        [jwt_audience],
      );
      // The Data API runs a request without a role claim as `anonymous`.
      // migrate() created semantius_anonymous, which may execute get_file and
      // nothing else, so a signed file URL downloads without a login. WITH
      // INHERIT TRUE: a membership granted without it takes the member's
      // NOINHERIT since PostgreSQL 16, and would give it none of the privileges.
      await pool.query(`GRANT semantius_anonymous TO anonymous WITH INHERIT TRUE`);
    } finally {
      await pool.end();
    }

    // Step 8: Save slug to _settings if provided
    if (name) {
      enterStep("save slug");
      const slugPool = new Pool({ connectionString: connectionUri });
      try {
        await slugPool.query(
          `INSERT INTO _settings (name, value) VALUES ('slug', $1)
           ON CONFLICT (name) DO UPDATE SET value = $1`,
          [name],
        );
      } finally {
        await slugPool.end();
      }
    }

    // Build pooler URL and direct URL from connection parameters
    const params = (connection.connection_parameters ?? {}) as Record<string, string>;
    const poolerHost = params.pooler_host ?? params.host;
    const databaseUrl = poolerHost
      ? `postgresql://${params.role}:${params.password}@${poolerHost}/${params.database}?sslmode=require`
      : connectionUri;
    const directHost = params.host;
    const databaseUrlDirect = directHost
      ? `postgresql://${params.role}:${params.password}@${directHost}/${params.database}?sslmode=require`
      : connectionUri;

    console.log({
      message: `${ROUTE} succeeded`,
      route: ROUTE,
      ray_id: rayId,
      project_name,
      project_id: projectId,
      project_created: projectCreated,
      elapsed_ms: Date.now() - started,
    });

    // Success response
    return c.json({
      success: true,
      project_id: projectId,
      branch_id: branchId,
      database_name: databaseName,
      database_url: databaseUrl,
      database_url_direct: databaseUrlDirect,
      connection,
      data_api: dataApiResult,
    });
  } catch (error) {
    const details = logFailure(
      {
        ...requestContext,
        step,
        project_id: projectId,
        project_created: projectCreated,
        elapsed_ms: Date.now() - started,
      },
      error,
    );
    return c.json(
      {
        success: false,
        error: details.message,
        step,
        project_id: projectId ?? null,
        project_created: projectCreated,
        ray_id: rayId ?? null,
      },
      500,
    );
  }
});

export default route;
