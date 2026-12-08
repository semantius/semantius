/**
 * @semantius/neon-provisioner - Neon API v2 client
 *
 * Helper functions for interacting with the Neon API v2:
 *   https://neon.com/api_spec/release/v2.json
 *
 * All functions take the Neon API key (NEON_API_KEY_<NEON_ORG_ID>) via options.
 */

import { errorMessage } from "./errors.js";

const NEON_API_BASE = "https://console.neon.tech/api/v2";

interface NeonApiOptions {
  apiKey: string;
}

const MAX_RETRIES = 10;
const RETRY_BASE_MS = 1000;

async function neonFetch(
  path: string,
  options: NeonApiOptions,
  init?: RequestInit,
): Promise<Response> {
  const url = `${NEON_API_BASE}${path}`;
  const fetchInit = {
    ...init,
    headers: {
      Authorization: `Bearer ${options.apiKey}`,
      "Content-Type": "application/json",
      Accept: "application/json",
      ...((init?.headers as Record<string, string>) ?? {}),
    },
  };

  const method = init?.method ?? "GET";

  for (let attempt = 0; attempt <= MAX_RETRIES; attempt++) {
    let res: Response;
    try {
      res = await fetch(url, fetchInit);
    } catch (error) {
      // A network failure names neither the call nor the attempt by itself.
      throw new Error(
        `Neon API ${method} ${path} got no response (attempt ${attempt + 1}): ${errorMessage(error)}`,
        { cause: error },
      );
    }
    if (res.status !== 423 || attempt === MAX_RETRIES) {
      return res;
    }
    const delay = RETRY_BASE_MS * Math.pow(2, attempt);
    console.warn(`[neon-api] 423 Locked on ${method} ${path}, retrying in ${delay}ms (attempt ${attempt + 1}/${MAX_RETRIES})`);
    await new Promise((r) => setTimeout(r, delay));
  }

  throw new Error("Unreachable");
}

/** The largest page GET /projects returns; without `limit` it returns 10. */
const PROJECTS_PAGE_SIZE = 400;

/** A bound on the pages read, so that a cursor that never ends cannot loop. */
const MAX_PROJECT_PAGES = 25;

/**
 * Find a project by its exact name. Returns the project, or null when the org
 * has none of that name.
 *
 * A project that exists but is missed here gets a duplicate from the caller,
 * which creates the project when this returns null. Hence every page is read,
 * and every project the list names as unavailable (one Neon did not fetch in
 * time) is fetched on its own. `search` only narrows the list: it matches a
 * part of a name or an id, so a name must still match exactly. Two projects
 * with the name are an error rather than a pick: which one holds the tenant's
 * data is known to the caller only.
 */
export async function findProjectByName(
  projectName: string,
  options: NeonApiOptions,
): Promise<Record<string, unknown> | null> {
  const matches: Array<Record<string, unknown>> = [];
  const unavailableIds: string[] = [];
  let cursor: string | undefined;

  for (let page = 1; ; page++) {
    if (page > MAX_PROJECT_PAGES) {
      throw new Error(
        `Listing projects named "${projectName}" did not end after ${MAX_PROJECT_PAGES} pages`,
      );
    }
    const params = new URLSearchParams({ search: projectName, limit: String(PROJECTS_PAGE_SIZE) });
    if (cursor) params.set("cursor", cursor);
    const res = await neonFetch(`/projects?${params}`, options);
    if (!res.ok) {
      const body = await res.text();
      throw new Error(`Failed to list projects (HTTP ${res.status}): ${body}`);
    }
    const data = (await res.json()) as {
      projects: Array<Record<string, unknown>>;
      unavailable_project_ids?: string[];
      pagination?: { cursor?: string };
    };
    matches.push(...data.projects.filter((p) => p.name === projectName));
    unavailableIds.push(...(data.unavailable_project_ids ?? []));

    const next = data.pagination?.cursor;
    if (data.projects.length < PROJECTS_PAGE_SIZE || !next || next === cursor) break;
    cursor = next;
  }

  for (const id of unavailableIds) {
    const project = await getProject(id, options);
    if (project.name === projectName) matches.push(project);
  }

  if (matches.length > 1) {
    const ids = matches.map((p) => p.id).join(", ");
    throw new Error(
      `${matches.length} Neon projects are named "${projectName}" (${ids}); ` +
        `remove or rename all but the tenant's own before provisioning again`,
    );
  }
  return matches[0] ?? null;
}

/** Get one project by id. */
export async function getProject(
  projectId: string,
  options: NeonApiOptions,
): Promise<Record<string, unknown>> {
  const res = await neonFetch(`/projects/${projectId}`, options);
  if (!res.ok) {
    const body = await res.text();
    throw new Error(`Failed to get project ${projectId} (HTTP ${res.status}): ${body}`);
  }
  const data = (await res.json()) as { project: Record<string, unknown> };
  return data.project;
}

/**
 * Create a new Neon project.
 * Returns the full create-project response (project, connection_uris, etc.).
 */
export async function createProject(
  projectName: string,
  regionId: string,
  options: NeonApiOptions,
): Promise<Record<string, unknown>> {
  const res = await neonFetch("/projects", options, {
    method: "POST",
    body: JSON.stringify({
      project: {
        name: projectName,
        region_id: regionId,
      },
    }),
  });
  if (!res.ok) {
    const body = await res.text();
    throw new Error(`Failed to create project (HTTP ${res.status}): ${body}`);
  }
  return (await res.json()) as Record<string, unknown>;
}

/**
 * Get the connection URI for an existing project.
 * Requires database_name as a query parameter per the Neon API spec.
 */
export async function getProjectConnectionUri(
  projectId: string,
  databaseName: string,
  roleName: string,
  options: NeonApiOptions,
): Promise<Record<string, unknown>> {
  const params = new URLSearchParams({ database_name: databaseName, role_name: roleName });
  const res = await neonFetch(
    `/projects/${projectId}/connection_uri?${params}`,
    options,
  );
  if (!res.ok) {
    const body = await res.text();
    throw new Error(`Failed to get project connection URI (HTTP ${res.status}): ${body}`);
  }
  return (await res.json()) as Record<string, unknown>;
}

/**
 * List JWKS entries for a project.
 */
export async function listProjectJwks(
  projectId: string,
  options: NeonApiOptions,
): Promise<Array<Record<string, unknown>>> {
  const res = await neonFetch(`/projects/${projectId}/jwks`, options);
  if (!res.ok) {
    const body = await res.text();
    throw new Error(`Failed to list JWKS (HTTP ${res.status}): ${body}`);
  }
  const data = (await res.json()) as { jwks: Array<Record<string, unknown>> };
  return data.jwks ?? [];
}

/**
 * Add a JWKS entry for a project.
 */
export async function addProjectJwks(
  projectId: string,
  jwksUrl: string,
  jwtAudience: string,
  options: NeonApiOptions,
): Promise<Record<string, unknown>> {
  const res = await neonFetch(`/projects/${projectId}/jwks`, options, {
    method: "POST",
    body: JSON.stringify({
      jwks_url: jwksUrl,
      jwt_audience: jwtAudience,
      provider_name: "external",
    }),
  });
  if (!res.ok) {
    const body = await res.text();
    throw new Error(`Failed to add JWKS (HTTP ${res.status}): ${body}`);
  }
  return (await res.json()) as Record<string, unknown>;
}

/**
 * List roles on a branch. Returns the array of role objects.
 */
export async function listRoles(
  projectId: string,
  branchId: string,
  options: NeonApiOptions,
): Promise<Array<Record<string, unknown>>> {
  const res = await neonFetch(
    `/projects/${projectId}/branches/${branchId}/roles`,
    options,
  );
  if (!res.ok) {
    const body = await res.text();
    throw new Error(`Failed to list roles (HTTP ${res.status}): ${body}`);
  }
  const data = (await res.json()) as { roles: Array<Record<string, unknown>> };
  return data.roles ?? [];
}

/**
 * Delete a role on a branch by name.
 */
export async function deleteRole(
  projectId: string,
  branchId: string,
  roleName: string,
  options: NeonApiOptions,
): Promise<void> {
  const res = await neonFetch(
    `/projects/${projectId}/branches/${branchId}/roles/${roleName}`,
    options,
    { method: "DELETE" },
  );
  if (!res.ok && res.status !== 404) {
    const body = await res.text();
    throw new Error(`Failed to delete role ${roleName} (HTTP ${res.status}): ${body}`);
  }
}

/**
 * List branches for a project. Returns the array of branch objects.
 */
export async function listBranches(
  projectId: string,
  options: NeonApiOptions,
): Promise<Array<Record<string, unknown>>> {
  const res = await neonFetch(`/projects/${projectId}/branches`, options);
  if (!res.ok) {
    const body = await res.text();
    throw new Error(`Failed to list branches (HTTP ${res.status}): ${body}`);
  }
  const data = (await res.json()) as { branches: Array<Record<string, unknown>> };
  return data.branches ?? [];
}

/**
 * List databases on a branch. Returns the array of database objects.
 */
export async function listDatabases(
  projectId: string,
  branchId: string,
  options: NeonApiOptions,
): Promise<Array<Record<string, unknown>>> {
  const res = await neonFetch(
    `/projects/${projectId}/branches/${branchId}/databases`,
    options,
  );
  if (!res.ok) {
    const body = await res.text();
    throw new Error(`Failed to list databases (HTTP ${res.status}): ${body}`);
  }
  const data = (await res.json()) as { databases: Array<Record<string, unknown>> };
  return data.databases ?? [];
}

/**
 * Patch (refresh) the data API for a database on a branch.
 * Sends PATCH with an empty JSON body to trigger a cache reset.
 */
export async function patchDataApi(
  projectId: string,
  branchId: string,
  databaseName: string,
  options: NeonApiOptions,
): Promise<Record<string, unknown>> {
  const res = await neonFetch(
    `/projects/${projectId}/branches/${branchId}/data-api/${databaseName}`,
    options,
    {
      method: "PATCH",
      body: JSON.stringify({}),
    },
  );
  if (!res.ok) {
    const body = await res.text();
    throw new Error(`Failed to patch data API (HTTP ${res.status}): ${body}`);
  }
  return (await res.json()) as Record<string, unknown>;
}

/**
 * Create (enable) the data API for a database on a branch.
 */
export async function createDataApi(
  projectId: string,
  branchId: string,
  databaseName: string,
  jwksUrl: string,
  jwtAudience: string,
  options: NeonApiOptions,
): Promise<Record<string, unknown>> {
  const res = await neonFetch(
    `/projects/${projectId}/branches/${branchId}/data-api/${databaseName}`,
    options,
    {
      method: "POST",
      body: JSON.stringify({
        auth_provider: "external",
        jwks_url: jwksUrl,
        jwt_audience: jwtAudience,
      }),
    },
  );
  if (!res.ok) {
    const body = await res.text();
    throw new Error(`Failed to create data API (HTTP ${res.status}): ${body}`);
  }
  return (await res.json()) as Record<string, unknown>;
}
