import { createHmac, timingSafeEqual } from "node:crypto";
import type { CallDecide, CallDecision } from "./protocol.ts";

/** A credential request, as the deployment's broker sends it. */
export interface CredentialRequest {
  type: "credential";
  /** The credential's name, such as `"gmail"`. */
  credential: string;
  /** Who the call acts for. */
  principal: string;
  /** The calling agent's ID. */
  agent: string;
  /** The tool call's ID, if a call needs the credential. */
  call: string | null;
  /** `true` when the service refused the last token the broker gave. */
  refused: boolean;
}

/**
 * What the broker answers a credential request: a token, a URL and headers, a link to sign in at,
 * or an error.
 */
export type CredentialAnswer =
  | { token?: string; url?: string; headers?: Record<string, string>; expires_in?: number }
  | { authorize: string }
  | { error: string };

/** Options for `endpoint`. */
export interface EndpointOptions {
  /**
   * The secret that config.yaml's `broker.secret` holds. Requests that it doesn't sign are
   * refused with `401`.
   */
  secret: string;
  /** Answers credential requests. Without it, a credential request is answered `404`. */
  credentials?: (request: CredentialRequest) => CredentialAnswer | Promise<CredentialAnswer>;
}

/** The oldest and newest a request's `webhook-timestamp` may be, in seconds from now. */
const tolerance = 300;

/**
 * Returns a fetch handler for the deployment's broker endpoint: it checks each request's
 * signature, then answers app rules with `decide` and credential requests with
 * `options.credentials`.
 */
export function handleEndpoint(
  options: EndpointOptions,
  decide: (call: CallDecide) => Promise<CallDecision>,
): (request: Request) => Promise<Response> {
  return async (request: Request): Promise<Response> => {
    const body = await request.text();
    if (!verify(options.secret, request.headers, body)) return json(401, { error: "The signature doesn't match." });

    const message = JSON.parse(body) as { type?: string };

    if (message.type === "decide") return answer(() => decide(message as CallDecide));
    if (message.type === "credential" && options.credentials) {
      const credentials = options.credentials;
      return answer(() => credentials(message as CredentialRequest));
    }

    return json(404, { error: `This endpoint doesn't answer ${message.type ?? "untyped"} requests.` });
  };
}

async function answer(run: () => unknown): Promise<Response> {
  try {
    return json(200, await run());
  } catch (error) {
    return json(500, { error: error instanceof Error ? error.message : String(error) });
  }
}

function json(status: number, value: unknown): Response {
  return new Response(JSON.stringify(value), { status, headers: { "content-type": "application/json" } });
}

/** Checks a Standard Webhooks signature, as the deployment signs its broker requests. */
export function verify(secret: string, headers: Headers, body: string, now = Date.now()): boolean {
  const id = headers.get("webhook-id");
  const timestamp = headers.get("webhook-timestamp");
  const signatures = headers.get("webhook-signature");
  if (!id || !timestamp || !signatures) return false;
  if (Math.abs(now / 1000 - Number(timestamp)) > tolerance) return false;

  const expected = Buffer.from(sign(secret, `${id}.${timestamp}.${body}`));

  return signatures.split(" ").some((given) => {
    const [version, signature] = given.split(",");
    const candidate = Buffer.from(signature ?? "");
    return version === "v1" && candidate.length === expected.length && timingSafeEqual(candidate, expected);
  });
}

function sign(secret: string, content: string): string {
  const key = secret.startsWith("whsec_") ? Buffer.from(secret.slice(6), "base64") : Buffer.from(secret);
  return createHmac("sha256", key).update(content).digest("base64");
}
