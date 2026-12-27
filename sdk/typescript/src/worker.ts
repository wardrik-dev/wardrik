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
  /** The call's ID. It stays the same when the call runs again, such as after a confirmation. */
  id: string | undefined;
  /** The calling agent's ID. Set by Wardrik, never by the model. */
  agent: string | undefined;
  /** The conversation the call is part of, or `undefined` for the agent's main conversation. */
  conversation: string | undefined;
  /** The run the call is part of. */
  run: string | undefined;
  /**
   * The person the call acts for. A worker that runs with an app token gets the ID that your app
   * names with `user`, as `cust_42`. A worker that runs with a `user:` token gets the whole ID, as `acme/@ana`.
   */
  user: string | undefined;
  /** The `metadata` your app attached to the message that started the run. Empty when it attached none. */
  metadata: Record<string, unknown>;
  /** The same each time Wardrik runs this call. Pass it to whatever the tool changes. */
  idempotencyKey: string | undefined;
  /** `true` when a person approved this call's `confirm`, so the call runs again. */
  confirmed: boolean;
  /** Aborts when Wardrik stops waiting for the call. */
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
   */
  confirm(message: string): void;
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
  | { status: "confirm"; message: string }
  | { status: "failed"; error: string };

/** What a tool's call came to: what `callTool` returns, and what a worker answers with. */
export type ToolOutcome = Ending & {
  /** The labels that the call gave its result with `context.label`, such as `["outside"]`. */
  labels: string[];
};

/** What a tool does with a call: its arguments, as `input` parses them, and its context. */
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

/** The parts of a call that Wardrik sets, as a test gives them to `callTool`. */
export type ToolCallFields = Partial<Pick<ToolContext, "id" | "agent" | "conversation" | "run" | "user" | "metadata">>;

class Denial extends Error {}
class Confirmation extends Error {}

/** @internal A tool's context, and the cost its call reported. */
export function buildContext(
  fields: ToolCallFields & { idempotencyKey?: string | undefined; confirmed: boolean; signal: AbortSignal },
): { context: ToolContext; costUsd: () => number | undefined; labels: () => string[] } {
  let costUsd: number | undefined;
  const labels = new Set<string>();
  const context: ToolContext = {
    id: fields.id,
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
    confirm(message: string) {
      if (!fields.confirmed) throw new Confirmation(message);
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
    if (error instanceof Confirmation) return { status: "confirm", message: error.message };
    return { status: "failed", error: error instanceof Error ? error.message : String(error) };
  }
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

/** One open socket: its server, and the tools registered on it. */
interface Connection {
  server: McpServer;
  transport: SocketTransport;
  tools: RegisteredTool[];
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
      return { ...refused(outcome.message), _meta: { confirmation: outcome.message } };
  }
}

const text = (value: unknown): string | undefined => (typeof value === "string" ? value : undefined);

/** The tools this process offers, and the socket it offers them over. */
export class Worker {
  readonly #tools = new Map<string, ToolDefinition<any>>();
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
    const replaced = this.#tools.has(tool.name);
    this.#tools.set(tool.name, tool);

    if (this.#connection && !replaced) this.#connection.tools.push(this.#register(this.#connection.server, tool));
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

  // A WebSocket that is refused says nothing of why, so the credential is
  // tried first with a plain request, which the server answers 426 when it is good.
  async #check(http: Http, signal: AbortSignal | undefined): Promise<void> {
    const late = AbortSignal.timeout(connectTimeout);
    await http.send("GET", "/v1/workers", { accept: [426], signal: signal ? AbortSignal.any([signal, late]) : late });
  }

  async #serve(url: string, http: Http, signal: AbortSignal | undefined, every: number): Promise<void> {
    const server = new McpServer({ name: this.#name, version: this.#version });
    const transport = new SocketTransport(url, http.token);
    const connection: Connection = { server, transport, tools: [] };
    for (const tool of this.#tools.values()) connection.tools.push(this.#register(server, tool));

    await server.connect(transport);
    this.#connection = connection;

    const closed = new Promise<void>((resolve) => {
      const onclose = transport.onclose;
      transport.onclose = () => {
        onclose?.();
        resolve();
      };
    });

    const stop = () => void transport.close();
    signal?.addEventListener("abort", stop, { once: true });
    const pinging = setInterval(() => ping(server, transport, every), every);

    try {
      await closed;
    } finally {
      clearInterval(pinging);
      signal?.removeEventListener("abort", stop);
      if (this.#connection === connection) this.#connection = undefined;
    }
  }

  #register(server: McpServer, tool: ToolDefinition<any>): RegisteredTool {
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
        ...describeLimits(tool),
      },
      async (args: unknown, ctx: ServerContext) => {
        const meta = ctx.mcpReq._meta ?? {};
        const metadata = meta["metadata"];
        const built = buildContext({
          id: text(meta["idempotencyKey"]),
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
 * the empty list once it has sent its last call. Then waits until it has answered every call, and
 * closes the socket. It waits `timeout` milliseconds at most in all.
 */
async function drain({ server, transport, tools }: Connection, timeout: number): Promise<void> {
  const deadline = Date.now() + timeout;
  const listed = transport.nextList();
  for (const tool of tools) tool.disable();
  await server.server.sendToolListChanged();
  await within(listed.then(() => server.server.ping()), deadline);
  await within(transport.answered(), deadline);
  await transport.close();
}

function within(promise: Promise<unknown>, deadline: number): Promise<unknown> {
  const left = Math.max(deadline - Date.now(), 0);
  return Promise.race([promise.catch(() => {}), sleep(left, undefined, { ref: false })]);
}

// Drops the socket where Wardrik doesn't answer a ping in time.
function ping(server: McpServer, transport: SocketTransport, within: number): void {
  const late = setTimeout(() => void transport.close(), within);
  server.server.ping().then(
    () => clearTimeout(late),
    () => {},
  );
}

/** MCP over one WebSocket, one JSON-RPC message to a text frame. */
class SocketTransport implements Transport {
  onclose?: () => void;
  onerror?: (error: Error) => void;
  onmessage?: (message: JSONRPCMessage) => void;

  readonly #url: string;
  readonly #token: string;
  #socket: WebSocket | undefined;
  #over = false;
  #listed: (() => void) | undefined;
  #answered: (() => void) | undefined;
  readonly #calls = new Set<unknown>();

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
        const error = new Error(`The socket to ${this.#url} failed`);
        if (open) this.onerror?.(error);
        else reject(error);
      };

      socket.onclose = () => this.#ended();

      socket.onmessage = (event: MessageEvent) => {
        try {
          const message = JSON.parse(String(event.data)) as JSONRPCMessage;
          this.#follow(message);
          this.onmessage?.(message);
        } catch (error) {
          this.onerror?.(error as Error);
        }
      };

      this.#socket = socket;
    });
  }

  async send(message: JSONRPCMessage): Promise<void> {
    this.#socket?.send(JSON.stringify(message));
    if (isListResult(message)) this.#listed?.();
    if (isAnswer(message)) this.#forget(message.id);
  }

  /** Keeps the IDs of the calls that Wardrik still waits on. */
  #follow(message: JSONRPCMessage): void {
    if (!("method" in message)) return;
    if (message.method === "tools/call" && "id" in message) this.#calls.add(message.id);
    if (message.method === "notifications/cancelled") this.#forget(message.params?.["requestId"]);
  }

  #forget(id: unknown): void {
    if (this.#calls.delete(id) && this.#calls.size === 0) this.#answered?.();
  }

  /** Resolves once the transport has sent an answer to every `tools/call` that Wardrik waits on. */
  answered(): Promise<void> {
    if (this.#calls.size === 0) return Promise.resolve();
    return new Promise((resolve) => (this.#answered = resolve));
  }

  /** Resolves once the transport sends the next answer to a `tools/list`. */
  nextList(): Promise<void> {
    return new Promise((resolve) => (this.#listed = resolve));
  }

  /** Closes the socket and ends the transport at once, since a peer that has gone may never answer. */
  async close(): Promise<void> {
    this.#socket?.close();
    this.#ended();
  }

  #ended(): void {
    if (this.#over) return;
    this.#over = true;
    this.onclose?.();
  }
}

function isAnswer(message: JSONRPCMessage): message is JSONRPCMessage & { id: unknown } {
  return "id" in message && ("result" in message || "error" in message);
}

function isListResult(message: JSONRPCMessage): boolean {
  return "result" in message && Array.isArray((message.result as { tools?: unknown }).tools);
}

function describeLimits(tool: ToolDefinition<any>): { _meta?: Record<string, number> } {
  const given = {
    ...(tool.timeout === undefined ? {} : { timeoutMs: tool.timeout }),
    ...(tool.maxResultBytes === undefined ? {} : { maxResultBytes: tool.maxResultBytes }),
  };

  return Object.keys(given).length === 0 ? {} : { _meta: given };
}
