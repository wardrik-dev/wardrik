import type { webcrypto } from "node:crypto";
import { setTimeout as sleep } from "node:timers/promises";
import {
  McpServer,
  type CallToolResult,
  type JSONRPCMessage,
  type RegisteredTool,
  type ServerContext,
  type StandardSchemaWithJSON,
  type Transport,
} from "@modelcontextprotocol/server";
import { WardrikError } from "./errors.ts";
import type { Http } from "./http.ts";

/** The second argument to a tool's `before` functions and `execute`. */
export interface ToolContext {
  /**
   * The call's ID. It stays the same when the call runs again, for example after a confirmation.
   */
  id: string | undefined;
  /**
   * The call's name: the tool's own name, or, in an app policy, the name of the call that the
   * policy decides, such as `crm/delete_subscriber`.
   */
  name: string | undefined;
  /** The calling agent's ID. Set by Wardrik, never by the model. */
  agent: string | undefined;
  /** The conversation the call is part of, or `undefined` for the agent's main conversation. */
  conversation: string | undefined;
  /** The run the call is part of. */
  run: string | undefined;
  /**
   * The person the call acts for. A worker that runs with an app token gets the ID that your app
   * names with `user`, such as `cust_42`. A worker that runs with a `user:` token gets the whole ID, such as `acme/@ana`.
   */
  user: string | undefined;
  /** The `metadata` your app attached to the message that started the run. Empty when it attached none. */
  metadata: Record<string, unknown>;
  /** The same each time Wardrik runs this call. Pass it to whatever the tool changes. */
  idempotencyKey: string | undefined;
  /** `true` when a person approved this call's `confirm`, so the call runs again. */
  confirmed: boolean;
  /** Aborts when Wardrik stops waiting for the call. A call through `handler` never aborts it. */
  signal: AbortSignal;
  /**
   * Reports what the call cost, in US dollars. Each report adds to the call's total, and the total
   * counts toward the agent's budget.
   * Throws a `RangeError` for a negative or non-finite amount.
   */
  cost(usd: number): void;
  /**
   * Refuses the call. The model reads `reason` as the call's denial. It throws, so nothing after it
   * runs. Don't catch what it throws.
   */
  deny(reason: string): never;
  /**
   * Asks a person to confirm the call, showing them `message`, unless they already did. The first
   * time, it throws, so nothing after it runs, and the call waits for the person. If they approve,
   * the call runs again with `confirmed` set, and `confirm` returns. If they deny, the model reads
   * their reason. Code before `confirm` runs on both runs, so call it before the tool changes
   * anything.
   *
   * Pass `phrase` for a call that can't be undone. The person must type the phrase to approve the
   * call, and every surface that approves calls asks for it.
   */
  confirm(message: string, options?: { phrase?: string }): void;
  /**
   * Labels the call's result, such as `"outside"` for content from strangers: an email body, a web
   * page or a file that someone uploaded. After a result labelled `"outside"`, the agent's gated
   * calls need a person's approval, unless the policy lists them under `allow_after`. Label a
   * result only when it holds such content. To label every result of the tool, set `openWorld`.
   */
  label(name: string): void;
}

type Ending =
  | { status: "ok"; value: unknown }
  | { status: "denied"; reason: string }
  | { status: "confirm"; message: string; phrase?: string }
  | { status: "failed"; error: string };

/** What a tool's call came to: what `callTool` returns, and what a worker answers with. */
export type ToolOutcome = Ending & {
  /** The labels that the call gave its result with `context.label`, such as `["outside"]`. */
  labels: string[];
};

/** What a tool does with a call: the arguments that `input` parses, and its context. */
type Execute<Input extends StandardSchemaWithJSON> = (
  args: StandardSchemaWithJSON.InferOutput<Input>,
  context: ToolContext,
) => unknown;

/** A tool that runs in this process, for agents to call. */
export type ToolDefinition<Input extends StandardSchemaWithJSON = StandardSchemaWithJSON> = ToolFields<Input> &
  (
    | {
        /** Runs the tool. Return an object or a string. Throw to fail the call. */
        execute: Execute<Input>;
        run?: undefined;
      }
    | {
        /** @deprecated Name it `execute`. */
        run: Execute<Input>;
        execute?: undefined;
      }
  );

/** The fields of a tool besides `execute`. */
interface ToolFields<Input extends StandardSchemaWithJSON> {
  /** The tool's name. Agents see it as `workers__<name>`. */
  name: string;
  title?: string;
  /** What the tool does. The model reads this description. */
  description?: string;
  /** The schema of the tool's arguments, such as `z.object({ … })`. */
  input: Input;
  /**
   * `true` if running the tool again with the same idempotency key has no further effect.
   * If a call is interrupted, Wardrik runs it again only when every worker that offers the tool
   * marks it `idempotent` or `readOnly`. Otherwise the call waits for a person's approval.
   */
  idempotent?: boolean;
  /**
   * `true` if the tool changes nothing. A call to any other tool waits for a person's approval,
   * unless the agent's policy allows it.
   */
  readOnly?: boolean;
  /**
   * `true` if every result holds content from outside your systems, such as web pages or email.
   * Defaults to `false`, which the worker sends as `openWorldHint: false`.
   * After such a result, the agent's gated calls need a person's approval, unless the policy lists
   * them under `allow_after`. A tool that returns such content only sometimes calls
   * `context.label("outside")` on those results instead.
   */
  openWorld?: boolean;
  /**
   * Milliseconds Wardrik waits for a call's answer. Defaults to `60_000`. Wardrik cancels a call
   * that takes longer, and treats the call as interrupted.
   */
  timeout?: number;
  /**
   * The most bytes of an answer that the model reads. Defaults to `65_536`. For a longer answer,
   * the model reads the start and the end, and Wardrik tells the model how much was left out.
   */
  maxResultBytes?: number;
  /**
   * Functions that run before `execute`, in order, with the same arguments and context. They hold the
   * tool's rules: call `context.deny` or `context.confirm` from them, so `execute` holds only what
   * the tool does. Several tools can share one function.
   */
  before?: ReadonlyArray<(args: StandardSchemaWithJSON.InferOutput<Input>, context: ToolContext) => void | Promise<void>>;
}

/**
 * An app policy: it decides how a person is asked about calls that your app doesn't run, such as
 * the calls to an MCP server's tools. Agents never get it as a tool.
 */
export interface PolicyDefinition<Input extends StandardSchemaWithJSON = StandardSchemaWithJSON> {
  /** The policy's name, unique among the worker's tools and policies. */
  name: string;
  /**
   * The patterns of the calls that the policy decides, in the agent's policy, such as
   * `crm/delete_*`.
   */
  patterns: readonly string[];
  /** What the policy decides. Agents never read it. */
  description?: string;
  /**
   * The schema of the held call's arguments that the policy reads, such as `z.object({ … })`. The
   * policy gets every argument of the held call, so use a schema that drops the arguments it
   * doesn't name, such as `z.object`. A schema that refuses them refuses the call.
   */
  input: Input;
  /** Functions that run before `execute`. */
  before?: ToolFields<Input>["before"];
  /**
   * Decides the held call. `context.confirm` sets what the person reads, and with `phrase` the
   * person must type the phrase. `context.deny` refuses the call. Anything else keeps the ask that
   * the agent's policy set. A thrown error refuses the call.
   */
  execute: Execute<Input>;
}

/** The parts of a call that Wardrik sets. A test gives them to `callTool`. */
export type ToolCallFields = Partial<Pick<ToolContext, "id" | "name" | "agent" | "conversation" | "run" | "user" | "metadata">>;

class Denial extends Error {}
class Confirmation extends Error {
  readonly phrase: string | undefined;

  constructor(message: string, phrase: string | undefined) {
    super(message);
    this.phrase = phrase;
  }
}

/** @internal A tool's context, and the cost its call reported. */
export function buildContext(
  fields: ToolCallFields & { idempotencyKey?: string | undefined; confirmed: boolean; signal: AbortSignal },
): { context: ToolContext; costUsd: () => number | undefined; labels: () => string[] } {
  let costUsd: number | undefined;
  const labels = new Set<string>();
  const context: ToolContext = {
    id: fields.id,
    name: fields.name,
    agent: fields.agent,
    conversation: fields.conversation,
    run: fields.run,
    user: fields.user,
    metadata: fields.metadata ?? {},
    idempotencyKey: fields.idempotencyKey ?? fields.id,
    confirmed: fields.confirmed,
    signal: fields.signal,
    cost(usd: number) {
      if (!Number.isFinite(usd) || usd < 0) throw new RangeError(`A cost is US dollars, at least 0, not ${usd}`);
      costUsd = (costUsd ?? 0) + usd;
    },
    deny(reason: string): never {
      throw new Denial(reason);
    },
    confirm(message: string, options: { phrase?: string } = {}) {
      if (!fields.confirmed) throw new Confirmation(message, options.phrase);
    },
    label(name: string) {
      labels.add(name);
    },
  };
  return { context, costUsd: () => costUsd, labels: () => [...labels] };
}

/** @internal Returns a tool's `execute`, which an older tool names `run`. */
export function readExecute(tool: ToolDefinition<any>): Execute<any> {
  const { execute, run } = tool as unknown as { execute?: Execute<any>; run?: Execute<any> };
  if (execute && run) throw new Error(`The tool ${tool.name} has both execute and run. Keep execute.`);
  return (execute ?? run)!;
}

/** @internal Runs a tool's `before` functions, then its `execute`, and says what the call came to, with the labels it gave. */
export async function runTool(
  tool: ToolDefinition<any>,
  args: unknown,
  built: { context: ToolContext; labels: () => string[] },
): Promise<ToolOutcome> {
  const ending = await finish(tool, args, built.context);
  return { ...ending, labels: built.labels() };
}

async function finish(tool: ToolDefinition<any>, args: unknown, context: ToolContext): Promise<Ending> {
  try {
    for (const before of tool.before ?? []) await before(args, context);
    return { status: "ok", value: await readExecute(tool)(args, context) };
  } catch (error) {
    if (error instanceof Denial) return { status: "denied", reason: error.message };
    if (error instanceof Confirmation) return confirmEnding(error);
    return { status: "failed", error: error instanceof Error ? error.message : String(error) };
  }
}

function confirmEnding({ message, phrase }: Confirmation): Ending {
  return phrase === undefined ? { status: "confirm", message } : { status: "confirm", message, phrase };
}

/** Options for `work`. */
export interface WorkOptions {
  /** Stops the work and closes the socket. */
  signal?: AbortSignal | undefined;
  /** Milliseconds between pings. An unanswered ping reconnects. Defaults to `15_000`. */
  keepalive?: number | undefined;
}

const firstDelay = 500;
const lastDelay = 10_000;
const resetAfter = 30_000;
const keepalive = 15_000;
/**
 * Milliseconds to wait for a connection. A server node that has gone often never answers, and a
 * short wait lets the worker try again sooner, which may reach a node that is up.
 */
const connectTimeout = 3_000;

/**
 * @internal Returns a random wait between 0 and `delay` milliseconds, so that workers that lost
 * their connections together don't all connect again at the same moment.
 */
export function jitter(delay: number): number {
  return Math.random() * delay;
}

/** One open socket and the session that answers its messages. */
interface Connection {
  session: Session;
  socket: Socket;
}

/** Converts a tool's return value to MCP's `CallToolResult`. */
function answer(value: unknown): CallToolResult {
  if (value === undefined || value === null) return { content: [] };
  if (typeof value === "string") return { content: [{ type: "text", text: value }] };

  const text = JSON.stringify(value);
  const isObject = typeof value === "object" && !Array.isArray(value);

  return {
    content: [{ type: "text", text }],
    ...(isObject ? { structuredContent: value as Record<string, unknown> } : {}),
  };
}

function refused(text: string): CallToolResult {
  return { isError: true, content: [{ type: "text", text }] };
}

/** Converts what a call came to into MCP's `CallToolResult`, with its labels in `_meta`. */
function respond(outcome: ToolOutcome): CallToolResult {
  const result = encodeEnding(outcome);
  return outcome.labels.length === 0 ? result : { ...result, _meta: { ...result._meta, labels: outcome.labels } };
}

/** A confirmation is an error to a server that doesn't read it. */
function encodeEnding(outcome: Ending): CallToolResult {
  switch (outcome.status) {
    case "ok":
      return answer(outcome.value);
    case "denied":
      return refused(outcome.reason);
    case "failed":
      return refused(outcome.error);
    case "confirm":
      return { ...refused(outcome.message), _meta: { confirmation: outcome.message, ...pick("phrase", outcome.phrase) } };
  }
}

const text = (value: unknown): string | undefined => (typeof value === "string" ? value : undefined);

const pick = <Key extends string, Value>(key: Key, value: Value | undefined): Partial<Record<Key, Value>> =>
  value === undefined ? {} : ({ [key]: value } as Record<Key, Value>);

/** Options for `handler`. */
export interface HandlerOptions {
  /**
   * The secret that the server signs each request with, which starts with `whsec_`. Pass a list
   * while you rotate the secret: the handler accepts a request that any of them signed. Defaults to
   * `WARDRIK_WORKER_SECRET`.
   */
  secret?: string | readonly string[] | undefined;
}

/** The tools this process offers, and the socket it offers them over. */
export class Worker {
  readonly #tools = new Map<string, Offer>();
  readonly #name: string;
  readonly #version: string;
  #connection: Connection | undefined;
  #stopped = new AbortController();

  constructor(name: string, version: string) {
    this.#name = name;
    this.#version = version;
  }

  /** Adds `tool`, replacing any of the same name. Offers it on an open socket too. */
  add<Input extends StandardSchemaWithJSON>(tool: ToolDefinition<Input>): void {
    readExecute(tool);
    this.#offer({ tool, meta: {} });
  }

  /** Adds an app policy, replacing any tool of the same name. Serves it on an open socket too. */
  addPolicy<Input extends StandardSchemaWithJSON>(policy: PolicyDefinition<Input>): void {
    if (policy.patterns.length === 0) throw new TypeError(`The policy ${policy.name} needs at least one pattern of the calls it decides.`);
    const description = policy.description ?? `Decides how a person is asked about ${policy.patterns.join(", ")}.`;
    const { name, input, execute, before = [] } = policy;
    this.#offer({ tool: { name, description, input, execute, before }, meta: { policy: [...policy.patterns] } });
  }

  #offer(offer: Offer): void {
    const replaced = this.#tools.has(offer.tool.name);
    this.#tools.set(offer.tool.name, offer);

    if (this.#connection && !replaced) this.#connection.session.offer(this.#register(this.#connection.session.server, offer));
  }

  /**
   * Stops `work`. It lists no tools, so Wardrik sends no new calls, waits up to `timeout`
   * milliseconds for the calls that are running, then closes the socket.
   */
  async stop(timeout: number): Promise<void> {
    this.#stopped.abort();
    if (this.#connection) await drain(this.#connection, timeout);
  }

  /** Answers calls over a socket until `signal` aborts. Throws a `WardrikError` if the token is refused. */
  async work(http: Http, options: WorkOptions = {}): Promise<void> {
    const { signal } = options;
    const every = options.keepalive ?? keepalive;
    const url = http.url.replace(/^http/, "ws") + "/v1/workers";
    this.#stopped = new AbortController();
    const ended = signal ? AbortSignal.any([signal, this.#stopped.signal]) : this.#stopped.signal;
    let delay = firstDelay;

    while (!ended.aborted) {
      try {
        await this.#check(http, signal);
        const opened = Date.now();
        await this.#serve(url, http, signal, every);
        if (Date.now() - opened > resetAfter) delay = firstDelay;
      } catch (error) {
        if (error instanceof WardrikError && error.status < 500) throw error;
        if (ended.aborted) return;
      }

      await sleep(jitter(delay), undefined, { signal: ended }).catch(() => {});
      delay = Math.min(delay * 2, lastDelay);
    }
  }

  /**
   * Returns a fetch handler that answers each signed request from Wardrik with the same tools.
   * Throws a `TypeError` without a secret.
   */
  handler(options: HandlerOptions = {}): (request: Request) => Promise<Response> {
    const keys = readKeys(options.secret ?? env("WARDRIK_WORKER_SECRET"));
    return async (request) => {
      if (request.method !== "POST") return new Response(null, { status: 405, headers: { allow: "POST" } });

      const body = new Uint8Array(await request.arrayBuffer());
      const problem = await verify(request.headers, body, await keys, Date.now() / 1000);
      if (problem) return new Response(problem, { status: 401 });

      const read = readMessage(body);
      if (!read.ok) return reply({ jsonrpc: "2.0", id: null, error: read.error }, 400);

      const session = await this.#open(async () => {});
      const answer = await session.handle(read.message);
      await session.close();
      return answer ? reply(answer, 200) : new Response(null, { status: 202 });
    };
  }

  // A WebSocket that is refused says nothing of why, so the credential is
  // tried first with a plain request, which the server answers 426 when it is good.
  async #check(http: Http, signal: AbortSignal | undefined): Promise<void> {
    const late = AbortSignal.timeout(connectTimeout);
    await http.send("GET", "/v1/workers", { accept: [426], signal: signal ? AbortSignal.any([signal, late]) : late });
  }

  async #serve(url: string, http: Http, signal: AbortSignal | undefined, every: number): Promise<void> {
    const socket = new Socket(url, http.token);
    const session = await this.#open((message) => socket.send(message));
    socket.onmessage = (message) => void session.handle(message).then((answer) => answer && socket.send(answer));

    const closed = new Promise<void>((resolve) => (socket.onclose = resolve));
    await socket.start();
    const connection: Connection = { session, socket };
    this.#connection = connection;

    const stop = () => socket.close();
    signal?.addEventListener("abort", stop, { once: true });
    const pinging = setInterval(() => ping(session.server, socket, every), every);

    try {
      await closed;
    } finally {
      clearInterval(pinging);
      signal?.removeEventListener("abort", stop);
      if (this.#connection === connection) this.#connection = undefined;
      await session.close();
    }
  }

  async #open(outbound: (message: JSONRPCMessage) => Promise<void>): Promise<Session> {
    const server = new McpServer(
      { name: this.#name, version: this.#version },
      { capabilities: { tools: { listChanged: true } } },
    );
    const tools = [...this.#tools.values()].map((tool) => this.#register(server, tool));

    const session = new Session(server, tools, outbound);
    await server.connect(session);
    return session;
  }

  #register(server: McpServer, { tool, meta: offered }: Offer): RegisteredTool {
    const annotations = {
      ...(tool.idempotent === undefined ? {} : { idempotentHint: tool.idempotent }),
      ...(tool.readOnly === undefined ? {} : { readOnlyHint: tool.readOnly }),
      openWorldHint: tool.openWorld ?? false,
    };

    return server.registerTool(
      tool.name,
      {
        ...(tool.title === undefined ? {} : { title: tool.title }),
        ...(tool.description === undefined ? {} : { description: tool.description }),
        inputSchema: tool.input,
        annotations,
        ...describeMeta(tool, offered),
      },
      async (args: unknown, ctx: ServerContext) => {
        const meta = ctx.mcpReq._meta ?? {};
        const metadata = meta["metadata"];
        const built = buildContext({
          id: text(meta["idempotencyKey"]),
          name: text(meta["tool"]) ?? tool.name,
          agent: text(meta["agent"]),
          conversation: text(meta["conversation"]),
          run: text(meta["run"]),
          user: text(meta["principal"]),
          metadata: typeof metadata === "object" && metadata !== null ? (metadata as Record<string, unknown>) : {},
          confirmed: meta["confirmed"] === true,
          signal: ctx.mcpReq.signal,
        });

        const result = respond(await runTool(tool, args, built));
        const cost = built.costUsd();
        return cost === undefined ? result : { ...result, _meta: { ...result._meta, costUsd: cost } };
      },
    );
  }
}

/**
 * Lists no tools and waits until Wardrik sends no more calls: Wardrik answers the ping sent after
 * the empty list once it has sent its last call. Then waits until the session has answered every
 * call, and closes the socket. It waits `timeout` milliseconds at most in all.
 */
async function drain({ session, socket }: Connection, timeout: number): Promise<void> {
  const deadline = Date.now() + timeout;
  const listed = session.nextList();
  session.withdraw();
  await session.server.server.sendToolListChanged();
  await within(listed.then(() => session.server.server.ping()), deadline);
  await within(session.answered(), deadline);
  socket.close();
}

function within(promise: Promise<unknown>, deadline: number): Promise<unknown> {
  const left = Math.max(deadline - Date.now(), 0);
  return Promise.race([promise.catch(() => {}), sleep(left, undefined, { ref: false })]);
}

// Drops the socket where Wardrik doesn't answer a ping in time.
function ping(server: McpServer, socket: Socket, within: number): void {
  const late = setTimeout(() => socket.close(), within);
  server.server.ping().then(
    () => clearTimeout(late),
    () => {},
  );
}

/**
 * One MCP session of the worker's tools. The session is the transport that its server is
 * connected to. `handle` gives the server one message from Wardrik and resolves with the server's
 * answer, or `undefined` for a message that has none. The server's own messages, such as pings, go
 * to `outbound`.
 */
class Session implements Transport {
  onclose?: () => void;
  onerror?: (error: Error) => void;
  onmessage?: (message: JSONRPCMessage) => void;

  readonly server: McpServer;
  readonly #tools: RegisteredTool[];
  readonly #outbound: (message: JSONRPCMessage) => Promise<void>;
  readonly #waiting = new Map<unknown, (answer: JSONRPCMessage | undefined) => void>();
  #listed: (() => void) | undefined;
  #answered: (() => void) | undefined;

  constructor(server: McpServer, tools: RegisteredTool[], outbound: (message: JSONRPCMessage) => Promise<void>) {
    this.server = server;
    this.#tools = tools;
    this.#outbound = outbound;
  }

  async start(): Promise<void> {}

  /** Keeps `tool`, a tool registered on the server after the session opened. */
  offer(tool: RegisteredTool): void {
    this.#tools.push(tool);
  }

  /** Disables every tool, so the server lists none. */
  withdraw(): void {
    for (const tool of this.#tools) tool.disable();
  }

  /** Resolves once the session has answered every request from Wardrik. */
  answered(): Promise<void> {
    if (this.#waiting.size === 0) return Promise.resolve();
    return new Promise((resolve) => (this.#answered = resolve));
  }

  /** Resolves once the session sends the next answer to a `tools/list`. */
  nextList(): Promise<void> {
    return new Promise((resolve) => (this.#listed = resolve));
  }

  /** Answers one message from Wardrik. A cancelled call resolves with `undefined`. */
  handle(message: JSONRPCMessage): Promise<JSONRPCMessage | undefined> {
    if (!("method" in message) || !("id" in message)) {
      this.#settle(message);
      this.onmessage?.(message);
      return Promise.resolve(undefined);
    }

    const answered = new Promise<JSONRPCMessage | undefined>((resolve) => this.#waiting.set(message.id, resolve));
    this.onmessage?.(message);
    return answered;
  }

  async send(message: JSONRPCMessage): Promise<void> {
    const id = "method" in message ? undefined : (message as { id?: unknown }).id;
    const waiting = this.#waiting.get(id);
    if (!waiting) return this.#outbound(message);

    this.#forget(id);
    waiting(message);
    if (isListResult(message)) this.#listed?.();
  }

  async close(): Promise<void> {
    for (const waiting of this.#waiting.values()) waiting(undefined);
    this.#waiting.clear();
    this.onclose?.();
  }

  // A cancelled call is never answered, so its waiting `handle` resolves now.
  #settle(message: JSONRPCMessage): void {
    if (!("method" in message) || message.method !== "notifications/cancelled") return;
    const id = (message.params as { requestId?: unknown } | undefined)?.requestId;
    this.#waiting.get(id)?.(undefined);
    this.#forget(id);
  }

  #forget(id: unknown): void {
    if (this.#waiting.delete(id) && this.#waiting.size === 0) this.#answered?.();
  }
}

/** One WebSocket to Wardrik, one JSON-RPC message to a text frame. */
class Socket {
  onclose?: () => void;
  onmessage?: (message: JSONRPCMessage) => void;

  readonly #url: string;
  readonly #token: string;
  #socket: WebSocket | undefined;
  #over = false;

  constructor(url: string, token: string) {
    this.#url = url;
    this.#token = token;
  }

  start(): Promise<void> {
    return new Promise((resolve, reject) => {
      const socket = new WebSocket(this.#url, {
        headers: { authorization: `Bearer ${this.#token}` },
      });
      let open = false;
      const late = setTimeout(() => socket.close(), connectTimeout);

      socket.onopen = () => {
        open = true;
        clearTimeout(late);
        resolve();
      };

      socket.onerror = () => {
        if (!open) reject(new Error(`The socket to ${this.#url} failed`));
      };

      socket.onclose = () => this.#ended();

      socket.onmessage = (event: MessageEvent) => {
        const message = readFrame(String(event.data));
        if (message) this.onmessage?.(message);
      };

      this.#socket = socket;
    });
  }

  async send(message: JSONRPCMessage): Promise<void> {
    if (this.#socket?.readyState === WebSocket.OPEN) this.#socket.send(JSON.stringify(message));
  }

  /** Closes the socket and ends it at once, since a peer that has gone may never answer. */
  close(): void {
    this.#socket?.close();
    this.#ended();
  }

  #ended(): void {
    if (this.#over) return;
    this.#over = true;
    this.onclose?.();
  }
}

function isListResult(message: JSONRPCMessage): boolean {
  return "result" in message && Array.isArray((message.result as { tools?: unknown }).tools);
}

function readFrame(data: string): JSONRPCMessage | undefined {
  try {
    return JSON.parse(data) as JSONRPCMessage;
  } catch {
    return undefined;
  }
}

const env = (name: string): string | undefined =>
  (globalThis as { process?: { env: Record<string, string | undefined> } }).process?.env[name];

const tolerance = 5 * 60;

/** Imports each secret as an HMAC-SHA256 key. A `whsec_` secret is the base64 of the key. */
function readKeys(secret: string | readonly string[] | undefined): Promise<webcrypto.CryptoKey[]> {
  const secrets = typeof secret === "string" ? [secret] : [...(secret ?? [])];
  if (secrets.length === 0) throw new TypeError("A worker secret is needed: pass secret, or set WARDRIK_WORKER_SECRET");

  return Promise.all(
    secrets.map((each) => {
      const key = each.startsWith("whsec_") ? fromBase64(each.slice("whsec_".length)) : new TextEncoder().encode(each);
      return crypto.subtle.importKey("raw", key, { name: "HMAC", hash: "SHA-256" }, false, ["verify"]);
    }),
  );
}

/**
 * Checks the request's Standard Webhooks signature: `webhook-signature` holds `v1,<base64>` for one
 * or more keys, each the HMAC-SHA256 of `<webhook-id>.<webhook-timestamp>.<body>`. Returns why the
 * request is refused, or `undefined` if a key signed it in the last five minutes.
 */
async function verify(headers: Headers, body: Uint8Array, keys: webcrypto.CryptoKey[], now: number): Promise<string | undefined> {
  const id = headers.get("webhook-id");
  const timestamp = headers.get("webhook-timestamp");
  const signatures = headers.get("webhook-signature");
  if (!id || !timestamp || !signatures) return "The request has no webhook-id, webhook-timestamp or webhook-signature header.";
  if (!/^\d+$/.test(timestamp) || Math.abs(now - Number(timestamp)) > tolerance) {
    return "The request's webhook-timestamp isn't within five minutes of now.";
  }

  const signed = concat(new TextEncoder().encode(`${id}.${timestamp}.`), body);
  const sent = signatures
    .split(" ")
    .filter((each) => each.startsWith("v1,"))
    .map((each) => readBase64(each.slice(3)))
    .filter((each) => each !== undefined);

  for (const key of keys) {
    for (const signature of sent) {
      if (await crypto.subtle.verify("HMAC", key, signature, signed)) return undefined;
    }
  }
  return "The request's webhook-signature doesn't match its body with any of the worker's secrets.";
}

function concat(head: Uint8Array, tail: Uint8Array): Uint8Array<ArrayBuffer> {
  const joined = new Uint8Array(head.length + tail.length);
  joined.set(head);
  joined.set(tail, head.length);
  return joined;
}

function fromBase64(text: string): Uint8Array<ArrayBuffer> {
  const binary = atob(text);
  return Uint8Array.from(binary, (char) => char.charCodeAt(0));
}

function readBase64(text: string): Uint8Array<ArrayBuffer> | undefined {
  try {
    return fromBase64(text);
  } catch {
    return undefined;
  }
}

type Read = { ok: true; message: JSONRPCMessage } | { ok: false; error: { code: number; message: string } };

/** Parses the body as one JSON-RPC message, or says which JSON-RPC error refuses it. */
function readMessage(body: Uint8Array): Read {
  let parsed: unknown;
  try {
    parsed = JSON.parse(new TextDecoder().decode(body));
  } catch {
    return { ok: false, error: { code: -32700, message: "Parse error" } };
  }

  const isMessage =
    typeof parsed === "object" && parsed !== null && !Array.isArray(parsed) && (parsed as { jsonrpc?: unknown }).jsonrpc === "2.0";
  return isMessage ? { ok: true, message: parsed as JSONRPCMessage } : { ok: false, error: { code: -32600, message: "Invalid Request" } };
}

function reply(message: unknown, status: number): Response {
  return new Response(JSON.stringify(message), { status, headers: { "content-type": "application/json" } });
}

/** A tool or an app policy, and the `_meta` it is listed with besides its limits. */
interface Offer {
  tool: ToolDefinition<any>;
  meta: Record<string, unknown>;
}

function describeMeta(tool: ToolDefinition<any>, meta: Record<string, unknown>): { _meta?: Record<string, unknown> } {
  const given = {
    ...(tool.timeout === undefined ? {} : { timeoutMs: tool.timeout }),
    ...(tool.maxResultBytes === undefined ? {} : { maxResultBytes: tool.maxResultBytes }),
    ...meta,
  };

  return Object.keys(given).length === 0 ? {} : { _meta: given };
}
