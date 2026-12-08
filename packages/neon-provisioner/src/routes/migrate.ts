import { Hono } from "hono";
import type { Bindings } from "../types.js";
import { migrate } from "../migrate.js";
import { logFailure } from "../errors.js";

const route = new Hono<{ Bindings: Bindings }>();

/**
 * POST /migrate
 *
 * Accepts a JSON body with:
 *   - database_url: string (required)
 *   - modules: string[]   (optional, defaults to _core alone)
 *
 * Returns JSON with migration result.
 */
route.post("/", async (c) => {
  let body: { database_url?: string; modules?: string[] };

  try {
    body = await c.req.json();
  } catch {
    return c.json({ success: false, error: "Invalid JSON body" }, 400);
  }

  const databaseUrl = body.database_url;

  if (!databaseUrl) {
    return c.json(
      {
        success: false,
        error: "database_url must be provided in the request body",
      },
      400,
    );
  }

  const rayId = c.req.header("cf-ray");
  try {
    const result = await migrate(databaseUrl, body.modules, { verbose: true });
    return c.json(result);
  } catch (error) {
    // database_url holds a password: it is not part of what is logged.
    const details = logFailure(
      { route: "/migrate", step: "migrate", ray_id: rayId, modules: body.modules },
      error,
    );
    return c.json({ success: false, error: details.message, ray_id: rayId ?? null }, 500);
  }
});

export default route;
