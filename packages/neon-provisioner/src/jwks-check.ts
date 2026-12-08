/**
 * @semantius/neon-provisioner - JWKS URL check
 *
 * Neon fetches the JWKS URL itself when a JWKS entry is added, and reports a
 * failure only as "error fetching the provided JWKS URL". Fetching the URL
 * here first, before any project exists, turns a broken URL into an error
 * that says what the URL returned. When this fetch succeeds and Neon's fails,
 * the fault lies on the path from Neon to the URL, not in the URL.
 *
 * The URL is normally on semantius.cloud, the zone this Worker runs in. A
 * global fetch() to its own zone goes straight to the zone's origin and skips
 * the Worker routed there (semantius-auth), unless the compatibility flag
 * global_fetch_strictly_public is set, as wrangler.jsonc does: with it the
 * request takes the public path that Neon's request takes.
 */

import { errorMessage } from "./errors.js";

const ATTEMPTS = 3;
const TIMEOUT_MS = 10_000;
const RETRY_BASE_MS = 1_000;
const BODY_SNIPPET_LENGTH = 200;

export interface JwksCheck {
  status: number;
  keys: number;
  ms: number;
  attempts: number;
}

type Attempt = { ok: true; status: number; keys: number } | { ok: false; problem: string };

async function fetchJwks(url: URL): Promise<Attempt> {
  let res: Response;
  try {
    res = await fetch(url, {
      headers: { Accept: "application/json" },
      signal: AbortSignal.timeout(TIMEOUT_MS),
    });
  } catch (error) {
    return { ok: false, problem: `no response: ${errorMessage(error)}` };
  }

  const text = await res.text();
  const where = [
    res.headers.get("server") && `server: ${res.headers.get("server")}`,
    res.headers.get("cf-ray") && `cf-ray: ${res.headers.get("cf-ray")}`,
  ].filter(Boolean).join(", ");
  const snippet = text.replace(/\s+/g, " ").slice(0, BODY_SNIPPET_LENGTH);
  const describe = (what: string) =>
    `${what} (HTTP ${res.status}${where ? `, ${where}` : ""}): ${snippet}`;

  if (res.status !== 200) return { ok: false, problem: describe("not 200") };

  let body: unknown;
  try {
    body = JSON.parse(text);
  } catch {
    return { ok: false, problem: describe("not JSON") };
  }
  const keys = (body as { keys?: unknown }).keys;
  if (
    !Array.isArray(keys) || keys.length === 0 ||
    !keys.every((k) => typeof (k as { kty?: unknown })?.kty === "string")
  ) {
    return { ok: false, problem: describe("not a key set with at least one key") };
  }
  return { ok: true, status: res.status, keys: keys.length };
}

/**
 * Fetches the JWKS URL until it answers with a usable key set, at most
 * ATTEMPTS times; a passing check reports what it got. Throws when the URL is
 * not https or never answers with a key set, naming the last problem.
 */
export async function checkJwksUrl(jwksUrl: string): Promise<JwksCheck> {
  let url: URL;
  try {
    url = new URL(jwksUrl);
  } catch {
    throw new Error(`JWKS URL is not a URL: ${jwksUrl}`);
  }
  if (url.protocol !== "https:") {
    throw new Error(`JWKS URL must use https: ${jwksUrl}`);
  }

  let problem = "";
  for (let attempt = 1; attempt <= ATTEMPTS; attempt++) {
    const started = Date.now();
    const result = await fetchJwks(url);
    const ms = Date.now() - started;
    if (result.ok) return { status: result.status, keys: result.keys, ms, attempts: attempt };

    problem = `${result.problem} [${ms} ms]`;
    console.warn(`[jwks-check] ${jwksUrl} attempt ${attempt}/${ATTEMPTS}: ${problem}`);
    if (attempt < ATTEMPTS) {
      await new Promise((r) => setTimeout(r, RETRY_BASE_MS * attempt));
    }
  }
  throw new Error(`JWKS URL ${jwksUrl} is not usable after ${ATTEMPTS} attempts: ${problem}`);
}
