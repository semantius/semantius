import { Hono } from "hono";
import type { Bindings } from "../types.js";
import { patchDataApi } from "../neon-api.js";
import { resolveNeonApiKey } from "../neon-org.js";
import { logFailure } from "../errors.js";
import { Pool } from "@neondatabase/serverless";

const route = new Hono<{ Bindings: Bindings }>();

/**
 * POST /refresh_cache
 *
 * Resets the Neon Data API cache for a specific database, then updates the
 * cache_version setting in the _settings table so downstream consumers know
 * the cache has been refreshed.
 *
 * Accepts JSON body:
 *   - project_id:    string  (required)
 *   - branch_id:     string  (required)
 *   - database_name: string  (required)
 *   - database_url:  string  (required)
 *   - neon_org_id:   string  (required, "free" | "paid" — selects NEON_API_KEY_<ALIAS>)
 *
 * Returns JSON with success status and cache_reset_ts on success.
 */
route.post("/", async (c) => {
  let body: {
    project_id?: string;
    branch_id?: string;
    database_name?: string;
    database_url?: string;
    neon_org_id?: string;
  };

  try {
    body = await c.req.json();
  } catch {
    return c.json({ success: false, error: "Invalid JSON body" }, 400);
  }

  const { project_id, branch_id, database_name, database_url } = body;

  if (!project_id || !branch_id || !database_name || !database_url) {
    return c.json(
      {
        success: false,
        error: "project_id, branch_id, database_name, and database_url are all required",
      },
      400,
    );
  }

  const keyResult = resolveNeonApiKey(c.env, body.neon_org_id);

  if (!keyResult.ok) {
    return c.json({ success: false, error: keyResult.error }, keyResult.status);
  }

  const apiKey = keyResult.apiKey;

  const cache_reset_ts = new Date().toISOString().replace(/(\.\d{3})Z$/, "$1000+00:00");

  const rayId = c.req.header("cf-ray");
  let step = "patch Data API";
  try {
    // Step 1: PATCH the Neon Data API to trigger cache reset
    await patchDataApi(project_id, branch_id, database_name, { apiKey });

    // Step 2: Connect to the database and update _settings cache_version
    step = "save cache_version";
    const pool = new Pool({ connectionString: database_url });
    try {
      await pool.query(
        `INSERT INTO _settings (name, value) VALUES ('cache_version', $1)
         ON CONFLICT (name) DO UPDATE SET value = $1`,
        [cache_reset_ts],
      );
    } finally {
      await pool.end();
    }

    return c.json({ success: true, cache_reset_ts });
  } catch (error) {
    // database_url holds a password: it is not part of what is logged.
    const details = logFailure(
      {
        route: "/refresh_cache",
        step,
        ray_id: rayId,
        project_id,
        branch_id,
        database_name,
        neon_org_id: body.neon_org_id,
      },
      error,
    );
    return c.json({ success: false, error: details.message, step, ray_id: rayId ?? null }, 500);
  }
});

export default route;
