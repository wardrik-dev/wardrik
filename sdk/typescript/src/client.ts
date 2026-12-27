import type { StandardSchemaWithJSON } from "@modelcontextprotocol/server";
import { Agent, type AgentOptions } from "./agent.ts";
import type { Handlers, ListenOptions } from "./events.ts";
import { Http } from "./http.ts";
import { Operations, type Inputs, type OperationId, type Outputs } from "./operations.ts";
import type { WardrikEvent } from "./protocol.ts";
import { Runner, type CallOptions } from "./runner.ts";
import { handleEndpoint, type EndpointOptions } from "./endpoint.ts";
import { Worker, type Rule, type ToolDefinition, type WorkOptions } from "./worker.ts";

/** This SDK's version. */
export const version = "0.1.30";

/** Options for `new Wardrik()`. */
export interface WardrikOptions {
  /**
   * The server's URL. Defaults to `WARDRIK_URL`, then `http://127.0.0.1:4747`. The URL can carry
   * the token, as in `https://wdk_...@agents.example.com` or `https://:wdk_...@agents.example.com`.
   */
  url?: string;
  /** Sent as `Authorization: Bearer`. Defaults to the token in the URL, then `WARDRIK_TOKEN`. */
  token?: string;
  /**
   * The person an app token acts for, by their ID in your app, as `"cust_42"`. Sent as the
   * `Wardrik-User` header. Leave it out for any other token.
   */
  user?: string;
  /** The `fetch` to use. Defaults to the global one. */
  fetch?: typeof fetch;
  /** This process's name as a tool worker. Defaults to `"wardrik-sdk"`. */
  name?: string;
}

const env = (name: string): string | undefined =>
  (globalThis as { process?: { env: Record<string, string | undefined> } }).process?.env[name];

/**
 * Returns the URL without its token, and the token to send. The token is the URL's password, with
 * any name before it, or its name if it has no password. `fetch` refuses a URL that carries
 * credentials, so the token moves to the `Authorization` header.
 */
const connect = (url: string, token: string | undefined): { url: string; token: string } => {
  const parsed = new URL(url);
  const carried = decodeURIComponent(parsed.password || parsed.username);
  if (carried && token) {
    throw new TypeError("The URL and the token option or WARDRIK_TOKEN both carry a token. Remove one of them");
  }

  const sent = carried || token;
  if (!sent) throw new TypeError("Wardrik needs a token: pass token, put it in the URL, or set WARDRIK_TOKEN");

  parsed.username = "";
  parsed.password = "";
  return { url: carried ? parsed.toString() : url, token: sent };
};

/**
 * A client for one Wardrik server.
 *
 * ```ts
 * const wardrik = new Wardrik();
 * const agent = wardrik.agent("support-bot");
 * await agent.define({ model: "anthropic:claude-sonnet-4-5" });
 *
 * for await (const event of agent.stream("What's on fire?")) {
 *   if (event.type === "wardrik.message.delta") process.stdout.write(event.data.delta);
 * }
 * ```
 *
 * Set `WARDRIK_URL` for a running server before using this example, with the token in it, as in
 * `https://wdk_...@agents.example.com`, or in `WARDRIK_TOKEN`.
 * The server must have the model provider key configured.
 * Throws a `TypeError` without a token, or with a token in both the URL and `WARDRIK_TOKEN`.
 */
export class Wardrik extends Operations {
  readonly #options: WardrikOptions;
  readonly #http: Http;
  readonly #runner: Runner;
  readonly #worker: Worker;

  constructor(options: WardrikOptions = {}) {
    const { url, token } = connect(
      options.url ?? env("WARDRIK_URL") ?? "http://127.0.0.1:4747",
      options.token ?? env("WARDRIK_TOKEN"),
    );
    const http = new Http(url, { token, user: options.user }, options.fetch ?? globalThis.fetch);
    const runner = new Runner(http);

    super(runner);
    this.#options = { ...options, url, token };
    this.#http = http;
    this.#runner = runner;
    this.#worker = new Worker(options.name ?? "wardrik-sdk", version);
  }

  /**
   * Returns a client that acts for the person `user`, with an app token. Makes no request.
   *
   * An app token acts for the people of its org. Each request names one of them, by their ID in
   * your app, and reaches only what that person owns: their agents, secrets and connections.
   * An operation that takes an owner takes `"me"` for the person.
   *
   * Integration fragment: `session` is your app's signed-in session, and `agentId` the person's
   * agent.
   *
   * ```ts
   * const wardrik = new Wardrik({ token: process.env.WARDRIK_APP_TOKEN });
   * const agent = wardrik.as(session.userId).agent(agentId, { conversation: chatId });
   * ```
   */
  as(user: string): Wardrik {
    return new Wardrik({ ...this.#options, user });
  }

  /**
   * Returns an agent, or one of its conversations. Makes no request.
   *
   * ```ts
   * const agent = wardrik.agent("support-bot");
   * const thread = wardrik.agent("support-bot", { conversation: "C1-1696.1234" });
   * ```
   */
  agent(id: string, options: AgentOptions = {}): Agent {
    return new Agent(this.#http, id, options);
  }

  /**
   * Runs an operation by its ID, with all its parameters in `input`.
   *
   * ```ts
   * await wardrik.run("agent.ask", { agent: "support-bot", content: "Hi" });
   * ```
   */
  run<Id extends OperationId>(id: Id, input: Inputs[Id], options: CallOptions = {}): Promise<Outputs[Id]> {
    return this.#runner.call(id, input, options);
  }

  /**
   * Calls the handler for each event type, with the cursor after it.
   *
   * Integration fragment: implement `saveRun` and load `savedCursor` from your database.
   *
   * ```ts
   * await wardrik.listen(
   *   { "wardrik.run.completed": (event, cursor) => saveRun(event, cursor) },
   *   { agents: ["support-bot"], after: savedCursor },
   * );
   * ```
   *
   * - Waits for each handler before the next event.
   * - Each event arrives at least once. Drop repeats by `event.id`.
   * - Resolves when `signal` aborts. Rejects with what a handler throws.
   */
  async listen(handlers: Handlers, options: ListenOptions): Promise<void> {
    const input = { agents: options.agents, types: Object.keys(handlers), after: options.after };
    const events = this.#runner.stream("events.list", input, { signal: options.signal });

    for await (const event of events) {
      const handler = handlers[event.type] as ((event: WardrikEvent, cursor: string) => unknown) | undefined;
      await handler?.(event, events.cursor!);
    }
  }

  /**
   * Adds a tool that runs in this process. Agents whose tools include `workers/*` call it as
   * `workers__<name>`.
   *
   * Integration fragment: import `z` from `zod` and configure your Stripe client as `stripe`.
   *
   * ```ts
   * wardrik.tool({
   *   name: "refund_order",
   *   description: "Refund an order in full.",
   *   input: z.object({ orderId: z.string() }),
   *   idempotent: true,
   *   run: ({ orderId }, { idempotencyKey }) =>
   *     stripe.refunds.create({ payment_intent: orderId }, { idempotencyKey }),
   * });
   *
   * await wardrik.work();
   * ```
   */
  tool<Input extends StandardSchemaWithJSON>(definition: ToolDefinition<Input>): this {
    this.#worker.add(definition);
    return this;
  }

  /**
   * Adds an app rule: code in this process that decides a tool call before it runs. A policy names
   * it in `app_rules`, with the tools it decides. `work` answers it over the worker's socket, and
   * `endpoint` answers it for the deployment's broker.
   *
   * ```ts
   * wardrik.rule("refunds", (call) =>
   *   Number(call.call.arguments["amount"]) > 10_000
   *     ? { effect: "ask", message: "Refunds over $100 need a person." }
   *     : { effect: "allow" },
   * );
   * ```
   */
  rule(name: string, decide: Rule): this {
    this.#worker.rule(name, decide);
    return this;
  }

  /**
   * Returns a fetch handler for the deployment's broker: it answers the app rules added with `rule`,
   * and credential requests with `options.credentials`. It refuses a request that `options.secret`
   * doesn't sign. config.yaml's `broker` lists the app rules it answers in `app_rules`.
   *
   * ```ts
   * export default { fetch: wardrik.endpoint({ secret: process.env.BROKER_SECRET! }) };
   * ```
   */
  endpoint(options: EndpointOptions): (request: Request) => Promise<Response> {
    return handleEndpoint(options, (call) => this.#worker.decide(call));
  }

  /**
   * Answers calls to the tools added with `tool`, and the app rules added with `rule`, until `signal`
   * aborts. Reconnects after a drop.
   * Throws a `WardrikError` if the token is refused.
   */
  work(options: WorkOptions = {}): Promise<void> {
    return this.#worker.work(this.#http, options);
  }
}
