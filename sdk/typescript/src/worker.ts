import { setTimeout as sleep } from "node:timers/promises";
import {
  McpServer,
  type CallToolResult,
  type JSONRPCMessage,
  type ServerContext,
  type StandardSchemaWithJSON,
  type Transport,
} from "@modelcontextprotocol/server";
import { WardrikError } from "./errors.ts";
import type { Http } from "./http.ts";
import type { CallDecide, CallDecision } from "./protocol.ts";

/**
 * Decides a tool call before it runs: allow it, ask a person, or deny it. Throw to have the
 * deployment apply the app rule's `on_failure`.
 */
export type Rule = (call: CallDecide) => CallDecision | Promise<CallDecision>;

/** The second argument to a tool's `run`. */
export interface ToolContext {
  /** The calling agent's ID. Set by Wardrik, never by the model. */
  agent: string | undefined;
  /** The run the call is part of. */
  run: string | undefined;
  /** The same each time Wardrik runs this call. Pass it to whatever the tool changes. */
  idempotencyKey: string | undefined;
  /** Aborts when Wardrik stops waiting for the call. */
  signal: AbortSignal;
  /**
   * Reports what the call cost, in US dollars. Each report adds to the call's total, and the total
   * counts toward the agent's budget.
   * Throws a `RangeError` for a negative or non-finite amount.
   */
  cost(usd: number): void;
}

/** A tool that runs in this process, for agents to call. */
export interface ToolDefinition<Input extends StandardSchemaWithJSON = StandardSchemaWithJSON> {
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
   * Milliseconds Wardrik waits for a call's answer. Defaults to `60_000`. Wardrik cancels a call
   * that takes longer, and treats the call as interrupted.
   */
  timeout?: number;
  /**
   * The most bytes of an answer that the model reads. Defaults to `65_536`. For a longer answer,
   * the model reads the start and the end, and Wardrik tells the model how much was left out.
   */
  maxResultBytes?: number;
  /** Runs the tool. Return an object or a string. Throw to fail the call. */
  run(args: StandardSchemaWithJSON.InferOutput<Input>, context: ToolContext): unknown;
}

/** Options for `work`. */
export interface WorkOptions {
  /** Stops the work and closes the socket. */
  signal?: AbortSignal | undefined;
  /** Milliseconds between pings. An unanswered ping reconnects. Defaults to `15_000`. */
  keepalive?: number | undefined;
}

const firstDelay = 500;
const lastDelay = 30_000;
const keepalive = 15_000;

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

function failed(error: unknown): CallToolResult {
  const text = error instanceof Error ? error.message : String(error);
  return { isError: true, content: [{ type: "text", text }] };
}

/** The tools this process offers, and the socket it offers them over. */
export class Worker {
  readonly #tools = new Map<string, ToolDefinition<any>>();
  readonly #rules = new Map<string, Rule>();
  #socket: SocketTransport | undefined;
  readonly #name: string;
  readonly #version: string;
  #server: McpServer | undefined;

  constructor(name: string, version: string) {
    this.#name = name;
    this.#version = version;
  }

  /** Adds `tool`, replacing any of the same name. Offers it on an open socket too. */
  add<Input extends StandardSchemaWithJSON>(tool: ToolDefinition<Input>): void {
    const replaced = this.#tools.has(tool.name);
    this.#tools.set(tool.name, tool);

    if (this.#server && !replaced) this.#register(this.#server, tool);
  }

  /** Adds the app rule `name`, replacing any of the same name. Offers it on an open socket too. */
  rule(name: string, decide: Rule): void {
    const added = !this.#rules.has(name);
    this.#rules.set(name, decide);

    if (this.#socket && added) {
      const params = { app_rules: [...this.#rules.keys()] };
      void this.#socket.send({ jsonrpc: "2.0", method: "notifications/app_rules/list_changed", params });
    }
  }

  /** Decides `call` with the app rule it names. Throws if this process has no such app rule. */
  async decide(call: CallDecide): Promise<CallDecision> {
    const decide = this.#rules.get(call.app_rule);
    if (!decide) throw new Error(`This process has no app rule ${call.app_rule}`);
    return decide(call);
  }

  /** Answers calls over a socket until `signal` aborts. Throws a `WardrikError` if the token is refused. */
  async work(http: Http, options: WorkOptions = {}): Promise<void> {
    const { signal } = options;
    const every = options.keepalive ?? keepalive;
    const url = http.url.replace(/^http/, "ws") + "/v1/workers";
    let delay = firstDelay;

    while (!signal?.aborted) {
      try {
        await this.#check(http, signal);
        const opened = Date.now();
        await this.#serve(url, http, signal, every);
        if (Date.now() - opened > lastDelay) delay = firstDelay;
      } catch (error) {
        if (error instanceof WardrikError && error.status < 500) throw error;
        if (signal?.aborted) return;
      }

      await sleep(delay, undefined, signal ? { signal } : {}).catch(() => {});
      delay = Math.min(delay * 2, lastDelay);
    }
  }

  // A WebSocket that is refused says nothing of why, so the credential is
  // tried first with a plain request, which the server answers 426 when it is good.
  async #check(http: Http, signal: AbortSignal | undefined): Promise<void> {
    await http.send("GET", "/v1/workers", { accept: [426], signal });
  }

  async #serve(url: string, http: Http, signal: AbortSignal | undefined, every: number): Promise<void> {
    const server = new McpServer({ name: this.#name, version: this.#version });
    for (const tool of this.#tools.values()) this.#register(server, tool);

    const transport = new SocketTransport(url, http.token);
    this.#offerRules(transport);
    await server.connect(transport);
    this.#answerRules(transport);
    this.#server = server;
    this.#socket = transport;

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
      if (this.#server === server) this.#server = undefined;
      if (this.#socket === transport) this.#socket = undefined;
    }
  }

  // The MCP server writes the initialize result, so the app rules are added to its `_meta` on the way out.
  #offerRules(transport: SocketTransport): void {
    const send = transport.send.bind(transport);

    transport.send = (message: JSONRPCMessage) => {
      const result = "result" in message ? (message.result as Record<string, any>) : undefined;
      if (!result || !("protocolVersion" in result)) return send(message);

      const meta = { ...(result["_meta"] ?? {}), app_rules: [...this.#rules.keys()] };
      return send({ ...message, result: { ...result, _meta: meta } } as JSONRPCMessage);
    };
  }

  // The MCP server doesn't know calls/decide, so it is answered before the server sees it.
  #answerRules(transport: SocketTransport): void {
    const receive = transport.onmessage;

    transport.onmessage = (message: JSONRPCMessage) => {
      if (!("method" in message) || message.method !== "calls/decide" || !("id" in message)) {
        return receive?.(message);
      }

      const { id } = message;
      this.decide(message.params as unknown as CallDecide).then(
        (result) => void transport.send({ jsonrpc: "2.0", id, result } as unknown as JSONRPCMessage),
        (error: unknown) => {
          const text = error instanceof Error ? error.message : String(error);
          void transport.send({ jsonrpc: "2.0", id, error: { code: -32_000, message: text } });
        },
      );
    };
  }

  #register(server: McpServer, tool: ToolDefinition<any>): void {
    const annotations = {
      ...(tool.idempotent === undefined ? {} : { idempotentHint: tool.idempotent }),
      ...(tool.readOnly === undefined ? {} : { readOnlyHint: tool.readOnly }),
    };

    server.registerTool(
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
        let costUsd: number | undefined;
        const context: ToolContext = {
          agent: typeof meta["agent"] === "string" ? meta["agent"] : undefined,
          run: typeof meta["run"] === "string" ? meta["run"] : undefined,
          idempotencyKey: typeof meta["idempotencyKey"] === "string" ? meta["idempotencyKey"] : undefined,
          signal: ctx.mcpReq.signal,
          cost(usd: number) {
            if (!Number.isFinite(usd) || usd < 0) throw new RangeError(`A cost is US dollars, at least 0, not ${usd}`);
            costUsd = (costUsd ?? 0) + usd;
          },
        };

        let result: CallToolResult;
        try {
          result = answer(await tool.run(args, context));
        } catch (error) {
          result = failed(error);
        }
        return costUsd === undefined ? result : { ...result, _meta: { costUsd } };
      },
    );
  }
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

      socket.onopen = () => {
        open = true;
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
          this.onmessage?.(JSON.parse(String(event.data)) as JSONRPCMessage);
        } catch (error) {
          this.onerror?.(error as Error);
        }
      };

      this.#socket = socket;
    });
  }

  async send(message: JSONRPCMessage): Promise<void> {
    this.#socket?.send(JSON.stringify(message));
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

function describeLimits(tool: ToolDefinition<any>): { _meta?: Record<string, number> } {
  const given = {
    ...(tool.timeout === undefined ? {} : { timeoutMs: tool.timeout }),
    ...(tool.maxResultBytes === undefined ? {} : { maxResultBytes: tool.maxResultBytes }),
  };

  return Object.keys(given).length === 0 ? {} : { _meta: given };
}
