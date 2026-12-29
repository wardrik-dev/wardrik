import type { StandardSchemaWithJSON } from "@modelcontextprotocol/server";
import { Agent, type AgentOptions } from "./agent.ts";
import type { Handlers, ListenOptions } from "./events.ts";
import { Http } from "./http.ts";
import { Operations, type Inputs, type OperationId, type Outputs } from "./operations.ts";
import type { Erasure, PersonalDataLine, WardrikEvent } from "./protocol.ts";
import { Runner, type CallOptions } from "./runner.ts";
import { Worker, type HandlerOptions, type PolicyDefinition, type ToolDefinition, type WorkOptions } from "./worker.ts";

/** This SDK's version. */
export const version = "0.1.37";

/** Options for `new Wardrik()`. */
export interface WardrikOptions {
  /**
   * The server's URL. Defaults to `WARDRIK_URL`, then `http://127.0.0.1:4747`. The URL can carry
   * the token, such as `https://wdk_...@agents.example.com` or `https://:wdk_...@agents.example.com`.
   */
  url?: string;
  /** Sent as `Authorization: Bearer`. Defaults to the token in the URL, then `WARDRIK_TOKEN`. */
  token?: string;
  /**
   * The person an app token acts for, by their ID in your app, such as `"cust_42"`. Sent as the
   * `Wardrik-User` header. Leave it out for any other token.
   */
  user?: string;
  /** The `fetch` to use. Defaults to the global one. */
  fetch?: typeof fetch;
  /** This process's name as a tool worker. Defaults to `"wardrik-sdk"`. */
  name?: string;
  /**
   * How many times a request is sent again after the server answers `503` with a `Retry-After`
   * header, waiting the seconds it names. Defaults to 2.
   */
  maxRetries?: number;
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
 * Set `WARDRIK_URL` for a running server before using this example, with the token in it, such as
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
    const http = new Http(url, { token, user: options.user }, options.fetch ?? globalThis.fetch, options.maxRetries);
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
   * Returns everything the deployment holds about the person this client acts for, one line at a
   * time. The first line names the person, and each line after it has a `type`, such as
   * `conversation` or `secret`. A secret's line has its name and kind, never its value.
   *
   * Iterating throws a `TypeError` if the export ends before its last line, so a loop that
   * finishes has read the whole export.
   *
   * Integration fragment: `session` is your app's signed-in session.
   *
   * ```ts
   * const lines = [];
   * for await (const line of wardrik.as(session.userId).exportData()) lines.push(line);
   * ```
   */
  exportData(options: CallOptions = {}): AsyncIterable<PersonalDataLine> {
    return this.person.export("me", options);
  }

  /**
   * Deletes everything the deployment holds about the person this client acts for: their tokens,
   * agents, private conversations, secrets, saved settings, knowledge and workflow runs. Returns how
   * many of each it removed, and what it kept and why. Calling it again removes nothing more.
   *
   * Integration fragment: `session` is your app's signed-in session.
   *
   * ```ts
   * const { removed, kept } = await wardrik.as(session.userId).eraseData();
   * ```
   */
  eraseData(options: CallOptions = {}): Promise<Erasure> {
    return this.person.erase("me", options);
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
   *   execute: ({ orderId }, context) =>
   *     stripe.refunds.create({ payment_intent: orderId }, { idempotencyKey: context.idempotencyKey }),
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
   * Serves an app policy for the calls that `patterns` match. An app policy decides how a person is
   * asked about calls that your app doesn't run, such as the calls to an MCP server's tools.
   * Agents never get it as a tool. Each pattern uses the tool names of the agent's policy, such as
   * `crm/delete_*`.
   *
   * ```ts
   * wardrik.policy({
   *   name: "subscriber_deletion",
   *   patterns: ["crm/delete_subscriber"],
   *   input: z.object({ subscriber_ids: z.array(z.number()) }),
   *   execute: ({ subscriber_ids }, context) => {
   *     if (subscriber_ids.length > 1)
   *       context.confirm(`You are about to delete ${subscriber_ids.length} subscribers. Are you sure?`, { phrase: "DO IT!" });
   *   },
   * });
   * ```
   *
   * When the agent's policy holds a matching call for a person, the server calls `execute` with
   * the held call's arguments, and `context.name` is the held call's name. `execute` answers in one
   * of three ways:
   *
   * 1. `context.confirm(message)` sets what the person reads. With `phrase`, the person must type
   *    the phrase.
   * 2. `context.deny(reason)` refuses the call. The model reads the reason.
   * 3. Anything else, such as returning, keeps the ask that the agent's policy set.
   *
   * An app policy can't let a call run. If no worker that serves it answers, the person gets the
   * plain ask, and a refusal is lost. Put a limit that must always hold in the agent's policy,
   * under `deny`. Throws a `TypeError` without a pattern.
   */
  policy<Input extends StandardSchemaWithJSON>(definition: PolicyDefinition<Input>): this {
    this.#worker.addPolicy(definition);
    return this;
  }

  /**
   * Answers calls to the tools added with `tool` until `signal` aborts. Reconnects after a drop.
   * Throws a `WardrikError` if the token is refused.
   */
  work(options: WorkOptions = {}): Promise<void> {
    return this.#worker.work(this.#http, options);
  }

  /**
   * Stops `work`. It lists no tools, so Wardrik sends no new calls, waits up to `timeout`
   * milliseconds for the calls that are running, then closes the socket. `timeout` defaults to `25_000`.
   */
  stop(options: { timeout?: number } = {}): Promise<void> {
    return this.#worker.stop(options.timeout ?? 25_000);
  }

  /**
   * Returns a fetch handler that answers calls to the tools added with `tool`, one signed HTTP
   * request from Wardrik at a time. Mount it at the URL that the deployment's `workers:` setting
   * names. Use it in place of `work` when Wardrik can reach your app and every tool answers within
   * your HTTP timeout.
   *
   * Integration fragment: `app` is your Hono app.
   *
   * ```ts
   * const tools = wardrik.handler();
   * app.post("/wardrik/tools", (c) => tools(c.req.raw));
   * ```
   *
   * The handler answers a request that the secret signed in the last five minutes, and refuses
   * any other with `401`. A tool's `context.signal` never aborts: if Wardrik stops waiting, it
   * closes the connection.
   * Throws a `TypeError` without a secret.
   */
  handler(options: HandlerOptions = {}): (request: Request) => Promise<Response> {
    return this.#worker.handler(options);
  }
}
