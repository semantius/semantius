#!/usr/bin/env -S deno run --no-config --no-lock --allow-net --allow-env --allow-read
/**
 * Sends POST /neon-provisioner to a running provisioner (`pnpm dev` locally,
 * or the deployed worker) and prints the response, the time it took, and the
 * failed step on a failure.
 *
 * The provisioner acts on real Neon orgs, locally too: `wrangler dev` reads
 * the Neon API keys from .dev.vars. A run with a new project name creates a
 * Neon project that nothing removes; a run with the name of an existing
 * project deletes and recreates its Data API roles and migrates its database.
 *
 *   pnpm neon-provisioner:trigger --help
 */

import { parseArgs } from "node:util";

const HELP = `Usage: pnpm neon-provisioner:trigger --project-name <name> --jwks-url <url> [options]

Sends POST /neon-provisioner and prints the response. Exits 0 on success.

Creates a real Neon project when none has this name (nothing removes it),
and on an existing project deletes and recreates the Data API roles and
migrates its database: use a throwaway project name.

Options:
  --project-name <name>   Neon project to find or create (required)
  --jwks-url <url>        JWKS endpoint for the Data API's JWT auth (required)
  --jwt-audience <aud>    JWT audience (default: test://<project-name>)
  --org <free|paid>       Neon org to provision in (default: free)
  --region <id>           Neon region for a new project (default: aws-us-east-1)
  --modules <a,b>         Modules to migrate (default: _core)
  --name <slug>           Tenant slug saved to _settings.slug
  --url <url>             Provisioner base URL (default: $NEON_PROVISIONER_URL,
                          else http://localhost:8787)
  --dry-run               Print the request and send nothing
  --show-secrets          Print passwords in the response instead of ***
  -h, --help              Show this help

The bearer token is $NEON_PROVISIONER_API_KEY, else NEON_PROVISIONER_API_KEY
from packages/neon-provisioner/.dev.vars.`;

function fail(message: string): never {
  console.error(`error: ${message}\n\nRun with --help for usage.`);
  Deno.exit(2);
}

let values;
try {
  ({ values } = parseArgs({
    args: Deno.args,
    strict: true,
    options: {
      "project-name": { type: "string" },
      "jwks-url": { type: "string" },
      "jwt-audience": { type: "string" },
      org: { type: "string", default: "free" },
      region: { type: "string", default: "aws-us-east-1" },
      modules: { type: "string", default: "_core" },
      name: { type: "string" },
      url: { type: "string" },
      "dry-run": { type: "boolean", default: false },
      "show-secrets": { type: "boolean", default: false },
      help: { type: "boolean", short: "h", default: false },
    },
  }));
} catch (error) {
  fail(error instanceof Error ? error.message : String(error));
}

if (values.help) {
  console.log(HELP);
  Deno.exit(0);
}

const projectName = values["project-name"];
const jwksUrl = values["jwks-url"];
if (!projectName) fail("--project-name is required");
if (!jwksUrl) fail("--jwks-url is required");

const baseUrl = (values.url ?? Deno.env.get("NEON_PROVISIONER_URL") ?? "http://localhost:8787")
  .replace(/\/+$/, "");
const endpoint = `${baseUrl}/neon-provisioner`;

const body: Record<string, unknown> = {
  project_name: projectName,
  jwks_url: jwksUrl,
  jwt_audience: values["jwt-audience"] ?? `test://${projectName}`,
  region_id: values.region,
  modules: values.modules.split(",").map((m) => m.trim()).filter(Boolean),
  neon_org_id: values.org,
};
if (values.name) body.name = values.name;

if (values["dry-run"]) {
  console.log(`POST ${endpoint}`);
  console.log(JSON.stringify(body, null, 2));
  Deno.exit(0);
}

/** Reads one variable from .dev.vars, the file `wrangler dev` reads its secrets from. */
async function readDevVar(name: string): Promise<string | undefined> {
  let text: string;
  try {
    text = await Deno.readTextFile(new URL("../.dev.vars", import.meta.url));
  } catch {
    return undefined;
  }
  for (const line of text.split(/\r?\n/)) {
    const m = line.match(/^\s*([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*?)\s*$/);
    if (m && m[1] === name) return m[2].replace(/^(["'])(.*)\1$/, "$2");
  }
  return undefined;
}

const apiKey = Deno.env.get("NEON_PROVISIONER_API_KEY") ??
  await readDevVar("NEON_PROVISIONER_API_KEY");
if (!apiKey) {
  fail("no API key: set NEON_PROVISIONER_API_KEY or add it to packages/neon-provisioner/.dev.vars");
}

/** A success response holds the new database's password, twice. */
function maskSecrets(value: unknown): unknown {
  if (typeof value === "string") {
    return value.replace(/(postgres(?:ql)?:\/\/[^:\s/@]+:)[^@\s]+@/gi, "$1***@");
  }
  if (Array.isArray(value)) return value.map(maskSecrets);
  if (value && typeof value === "object") {
    return Object.fromEntries(
      Object.entries(value).map(([k, v]) => [k, k === "password" ? "***" : maskSecrets(v)]),
    );
  }
  return value;
}

console.error(
  `POST ${endpoint}  project=${JSON.stringify(projectName)} org=${values.org} ` +
    `region=${values.region} modules=${(body.modules as string[]).join(",")}`,
);
console.error("Waiting for the provisioner (a new project takes a minute or more)...");

const started = Date.now();
let response: Response;
try {
  response = await fetch(endpoint, {
    method: "POST",
    headers: { "Content-Type": "application/json", Authorization: `Bearer ${apiKey}` },
    body: JSON.stringify(body),
  });
} catch (error) {
  console.error(`No response from ${endpoint}: ${error instanceof Error ? error.message : error}`);
  Deno.exit(1);
}
const text = await response.text();
const seconds = ((Date.now() - started) / 1000).toFixed(1);

const rayId = response.headers.get("cf-ray");
console.error(`HTTP ${response.status} after ${seconds}s${rayId ? `  cf-ray: ${rayId}` : ""}`);

let data: Record<string, unknown> | undefined;
try {
  data = JSON.parse(text);
} catch {
  console.log(text);
  Deno.exit(1);
}

console.log(JSON.stringify(values["show-secrets"] ? data : maskSecrets(data), null, 2));

if (data?.success !== true) {
  if (data?.step) console.error(`Failed at step: ${data.step}`);
  if (data?.project_created) {
    console.error(`This run created Neon project ${data.project_id}; it was not removed.`);
  }
  Deno.exit(1);
}
