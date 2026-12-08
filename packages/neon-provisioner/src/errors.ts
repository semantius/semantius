/**
 * @semantius/neon-provisioner - Error reporting
 *
 * The invocation log Cloudflare writes for a request carries only its method,
 * URL and status; the error text goes to the caller in the response body. A
 * failure is therefore logged here, once, with everything needed to find its
 * cause from Workers Logs alone.
 */

/** The Postgres error fields the neon driver (like pg) sets on a DatabaseError. */
const PG_FIELDS = [
  "severity",
  "code",
  "detail",
  "hint",
  "position",
  "internalPosition",
  "internalQuery",
  "where",
  "schema",
  "table",
  "column",
  "dataType",
  "constraint",
  "routine",
] as const;

/** How deep a chain of `cause`s is followed; a cycle must not loop forever. */
const MAX_CAUSE_DEPTH = 3;

/**
 * The password of a connection string. Request bodies and Neon responses
 * carry connection strings, and a driver may echo one in an error, so every
 * text that reaches a log line or a response passes through redact().
 */
const URL_PASSWORD = /(postgres(?:ql)?:\/\/[^:\s/@]+:)[^@\s]+@/gi;

export function redact(text: string): string {
  return text.replace(URL_PASSWORD, "$1***@");
}

export interface ErrorDetails {
  name?: string;
  message: string;
  stack?: string;
  /** Postgres error fields, when the error came from the database. */
  pg?: Record<string, string>;
  cause?: ErrorDetails;
}

/**
 * The text of a thrown value. The neon driver rejects a failed connection with
 * the WebSocket's ErrorEvent, which is not an Error and prints as
 * "[object ErrorEvent]"; its text is in `message`, or in the Error it carries.
 */
export function errorMessage(error: unknown): string {
  if (error instanceof Error) return error.message;
  if (error && typeof error === "object") {
    const { message, error: inner } = error as { message?: unknown; error?: unknown };
    if (typeof message === "string" && message !== "") return message;
    if (inner instanceof Error) return inner.message;
  }
  return String(error);
}

export function describeError(error: unknown, depth = 0): ErrorDetails {
  if (!(error instanceof Error)) {
    const details: ErrorDetails = { message: redact(errorMessage(error)) };
    if (error && typeof error === "object") {
      const type = (error as object).constructor?.name;
      if (type && type !== "Object") details.name = type;
      const inner = (error as { error?: unknown }).error;
      if (inner !== undefined && depth < MAX_CAUSE_DEPTH) {
        details.cause = describeError(inner, depth + 1);
      }
    }
    return details;
  }

  const details: ErrorDetails = { name: error.name, message: redact(error.message) };
  if (error.stack) details.stack = redact(error.stack);

  const pg: Record<string, string> = {};
  for (const field of PG_FIELDS) {
    const value = (error as unknown as Record<string, unknown>)[field];
    if (value !== undefined && value !== null && value !== "") {
      pg[field] = redact(String(value));
    }
  }
  if (Object.keys(pg).length > 0) details.pg = pg;

  if (error.cause !== undefined && depth < MAX_CAUSE_DEPTH) {
    details.cause = describeError(error.cause, depth + 1);
  }

  return details;
}

/**
 * Logs a failed request as one structured line and returns the error's
 * details for the response. `context` must never hold a secret or a
 * connection string: it is logged as it is.
 */
export function logFailure(
  context: { route: string; step?: string } & Record<string, unknown>,
  error: unknown,
): ErrorDetails {
  const details = describeError(error);
  const where = context.step ? `${context.route} failed at ${context.step}` : `${context.route} failed`;
  console.error({ message: `${where}: ${details.message}`, ...context, error: details });
  return details;
}
