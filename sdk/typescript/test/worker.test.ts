import assert from "node:assert/strict";
import { createServer } from "node:http";
import type { AddressInfo } from "node:net";
import { afterEach, beforeEach, test } from "node:test";
import { WebSocketServer, type WebSocket } from "ws";
import { z } from "zod";
import { Wardrik, WardrikError } from "../src/index.ts";
import { jitter } from "../src/worker.ts";

// Wardrik's side of a worker's socket: the MCP client, as Wardrik.HTTP.Worker is.
class Peer {
  readonly socket: WebSocket;
  readonly notifications: { method: string; params: unknown }[] = [];
  /** Whether it answers the worker's pings. */
  answering = true;
  #next = 1;
  #pending = new Map<number, (message: any) => void>();
  #waiting: (() => void)[] = [];

  constructor(socket: WebSocket) {
    this.socket = socket;
    socket.on("message", (data) => {
      const message = JSON.parse(String(data));
      if (message.method === "ping") return this.#pong(message.id);
      if ("id" in message) this.#pending.get(message.id)?.(message);
      else this.notifications.push(message);
      this.#waiting.splice(0).forEach((wake) => wake());
    });
  }

  #pong(id: number): void {
    if (this.answering) this.socket.send(JSON.stringify({ jsonrpc: "2.0", id, result: {} }));
  }

  /** The id of the request sent last. */
  get last(): number {
    return this.#next - 1;
  }

  request(method: string, params: object = {}): Promise<any> {
    const id = this.#next++;
    this.socket.send(JSON.stringify({ jsonrpc: "2.0", id, method, params }));
    return new Promise((resolve) => this.#pending.set(id, resolve));
  }

  notify(method: string, params: object = {}): void {
    this.socket.send(JSON.stringify({ jsonrpc: "2.0", method, params }));
  }

  async notified(method: string): Promise<void> {
    while (!this.notifications.some((n) => n.method === method)) {
      await new Promise<void>((wake) => this.#waiting.push(wake));
    }
  }

  async initialize(): Promise<any[]> {
    const init = await this.request("initialize", {
      protocolVersion: "2025-06-18",
      capabilities: {},
      clientInfo: { name: "wardrik", version: "0" },
    });
    assert.equal(init.result.protocolVersion, "2025-06-18");
    this.notify("notifications/initialized");
    return (await this.request("tools/list")).result.tools;
  }
}

let url: string;
let peers: Peer[];
let arrived: (peer: Peer) => void;
let close: () => Promise<void>;
let stop: AbortController;

const next = () => new Promise<Peer>((resolve) => (arrived = resolve));

beforeEach(async () => {
  peers = [];
  stop = new AbortController();
  const sockets = new WebSocketServer({ noServer: true });
  const authorized = (header: string | undefined) => header === "Bearer wardrik_secret";

  const server = createServer((request, response) => {
    const status = authorized(request.headers.authorization) ? 426 : 401;
    response.writeHead(status, { "content-type": "application/json" });
    response.end(JSON.stringify({ error: { type: status === 426 ? "upgrade_required" : "unauthorized", message: "…" } }));
  });

  server.on("upgrade", (request, socket, head) => {
    if (!authorized(request.headers.authorization)) return socket.destroy();
    sockets.handleUpgrade(request, socket, head, (ws) => {
      const peer = new Peer(ws);
      peers.push(peer);
      arrived?.(peer);
    });
  });

  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  url = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;

  close = () =>
    new Promise((resolve) => {
      for (const client of sockets.clients) client.terminate();
      server.closeAllConnections();
      server.close(() => resolve());
    });
});

afterEach(async () => {
  stop.abort();
  await close();
});

test("offers its tools with their hints, and answers a call with the call's idempotency key", async () => {
  const keys: (string | undefined)[] = [];
  const wardrik = new Wardrik({ url, token: "wardrik_secret", name: "shop" });

  wardrik
    .tool({
      name: "refund_order",
      description: "Refund an order in full.",
      input: z.object({ orderId: z.string() }),
      idempotent: true,
      run: ({ orderId }, { idempotencyKey }) => {
        keys.push(idempotencyKey);
        return { refund: "re_" + orderId };
      },
    })
    .tool({
      name: "look",
      input: z.object({}),
      readOnly: true,
      openWorld: true,
      timeout: 300_000,
      maxResultBytes: 262_144,
      run: () => "Nothing here.",
    })
    .tool({
      name: "fail",
      input: z.object({}),
      run: () => {
        throw new Error("No such order.");
      },
    });

  const arriving = next();
  const working = wardrik.work({ signal: stop.signal });
  const peer = await arriving;
  const tools = await peer.initialize();

  assert.deepEqual(
    tools.map((tool: any) => [tool.name, tool.annotations ?? {}]),
    [
      ["refund_order", { idempotentHint: true, openWorldHint: false }],
      ["look", { readOnlyHint: true, openWorldHint: true }],
      ["fail", { openWorldHint: false }],
    ],
  );
  assert.equal(tools[0].inputSchema.properties.orderId.type, "string");
  assert.deepEqual(
    tools.map((tool: any) => tool._meta),
    [undefined, { timeoutMs: 300_000, maxResultBytes: 262_144 }, undefined],
  );

  const refund = await peer.request("tools/call", {
    name: "refund_order",
    arguments: { orderId: "o_42" },
    _meta: { idempotencyKey: "wardrik_3f9a" },
  });

  assert.deepEqual(refund.result.structuredContent, { refund: "re_o_42" });
  assert.deepEqual(keys, ["wardrik_3f9a"]);

  const look = await peer.request("tools/call", { name: "look", arguments: {} });
  assert.deepEqual(look.result.content, [{ type: "text", text: "Nothing here." }]);

  const fail = await peer.request("tools/call", { name: "fail", arguments: {} });
  assert.equal(fail.result.isError, true);
  assert.deepEqual(fail.result.content, [{ type: "text", text: "No such order." }]);

  stop.abort();
  await working;
});

test("answers with the labels a call put on its result, failed or not", async () => {
  const wardrik = new Wardrik({ url, token: "wardrik_secret" });

  wardrik.tool({
    name: "read_email",
    input: z.object({ from: z.string() }),
    readOnly: true,
    execute: ({ from }, { label }) => {
      if (from === "customer") label("outside");
      return "An email.";
    },
  });

  wardrik.tool({
    name: "fetch",
    input: z.object({}),
    execute: (_args, context) => {
      context.label("outside");
      throw new Error("The page said no.");
    },
  });

  const arriving = next();
  const working = wardrik.work({ signal: stop.signal });
  const peer = await arriving;
  await peer.initialize();

  const outside = await peer.request("tools/call", { name: "read_email", arguments: { from: "customer" } });
  assert.deepEqual(outside.result._meta, { labels: ["outside"] });

  const inside = await peer.request("tools/call", { name: "read_email", arguments: { from: "team" } });
  assert.equal(inside.result._meta, undefined);

  const failed = await peer.request("tools/call", { name: "fetch", arguments: {} });
  assert.equal(failed.result.isError, true);
  assert.deepEqual(failed.result._meta, { labels: ["outside"] });

  stop.abort();
  await working;
});

test("answers with what a call cost, where its tool says, failed or not", async () => {
  const wardrik = new Wardrik({ url, token: "wardrik_secret" });

  wardrik.tool({
    name: "lookup",
    input: z.object({ paid: z.boolean() }),
    readOnly: true,
    run: ({ paid }, { cost }) => {
      if (paid) {
        cost(0.002);
        cost(0.001);
      }
      return { found: true };
    },
  });

  wardrik.tool({
    name: "charge",
    input: z.object({}),
    run: (_args, { cost }) => {
      cost(0.25);
      throw new Error("Declined.");
    },
  });

  const arriving = next();
  const working = wardrik.work({ signal: stop.signal });
  const peer = await arriving;
  await peer.initialize();

  const paid = await peer.request("tools/call", { name: "lookup", arguments: { paid: true } });
  assert.equal(paid.result._meta.costUsd.toFixed(3), "0.003");

  const free = await peer.request("tools/call", { name: "lookup", arguments: { paid: false } });
  assert.equal(free.result._meta, undefined);

  const charged = await peer.request("tools/call", { name: "charge", arguments: {} });
  assert.equal(charged.result.isError, true);
  assert.equal(charged.result._meta.costUsd, 0.25);

  stop.abort();
  await working;
});

test("tells a tool which agent and run a call is for", async () => {
  const seen: unknown[] = [];
  const wardrik = new Wardrik({ url, token: "wardrik_secret" });

  wardrik.tool({
    name: "whose",
    input: z.object({}),
    readOnly: true,
    run: (_args, { agent, run }) => {
      seen.push({ agent, run });
      return "ok";
    },
  });

  const arriving = next();
  const working = wardrik.work({ signal: stop.signal });
  const peer = await arriving;
  await peer.initialize();

  await peer.request("tools/call", {
    name: "whose",
    arguments: {},
    _meta: {
      agent: "agt_01JF8X7ZK4",
      run: "4bf92f3577b34da6a3ce929d0e0e4736",
    },
  });
  await peer.request("tools/call", {
    name: "whose",
    arguments: {},
    _meta: { agent: "agt_01JF8X5RQ2" },
  });
  await peer.request("tools/call", { name: "whose", arguments: {} });

  assert.deepEqual(seen, [
    {
      agent: "agt_01JF8X7ZK4",
      run: "4bf92f3577b34da6a3ce929d0e0e4736",
    },
    { agent: "agt_01JF8X5RQ2", run: undefined },
    { agent: undefined, run: undefined },
  ]);

  stop.abort();
  await working;
});

test("aborts a call Wardrik stops waiting for", async () => {
  const wardrik = new Wardrik({ url, token: "wardrik_secret" });
  let aborted!: () => void;
  const abort = new Promise<void>((resolve) => (aborted = resolve));

  let started!: () => void;
  const running = new Promise<void>((resolve) => (started = resolve));

  wardrik.tool({
    name: "hang",
    input: z.object({}),
    run: (_args, { signal }) =>
      new Promise((resolve) => {
        signal.addEventListener("abort", () => (aborted(), resolve("stopped")));
        started();
      }),
  });

  const arriving = next();
  const working = wardrik.work({ signal: stop.signal });
  const peer = await arriving;
  await peer.initialize();

  void peer.request("tools/call", { name: "hang", arguments: {} });
  await running;
  peer.notify("notifications/cancelled", { requestId: peer.last, reason: "Not answered in time." });

  await abort;
  stop.abort();
  await working;
});

test("tells Wardrik when a tool is added while it works", async () => {
  const wardrik = new Wardrik({ url, token: "wardrik_secret" });
  wardrik.tool({ name: "look", input: z.object({}), run: () => "…" });

  const arriving = next();
  const working = wardrik.work({ signal: stop.signal });
  const peer = await arriving;
  await peer.initialize();

  wardrik.tool({ name: "send", input: z.object({}), run: () => "…" });
  await peer.notified("notifications/tools/list_changed");

  const tools = (await peer.request("tools/list")).result.tools;
  assert.deepEqual(tools.map((tool: any) => tool.name), ["look", "send"]);

  stop.abort();
  await working;
});

test("opens its socket again after it drops", async () => {
  const wardrik = new Wardrik({ url, token: "wardrik_secret" });
  wardrik.tool({ name: "look", input: z.object({}), run: () => "…" });

  let arriving = next();
  const working = wardrik.work({ signal: stop.signal });
  const first = await arriving;
  await first.initialize();

  arriving = next();
  first.socket.terminate();
  const second = await arriving;

  assert.deepEqual((await second.initialize()).map((tool: any) => tool.name), ["look"]);
  stop.abort();
  await working;
});

test("stops by listing no tools, refusing new calls, and answering the calls it runs", async () => {
  const wardrik = new Wardrik({ url, token: "wardrik_secret" });
  let finish = () => {};
  const finished = new Promise<void>((resolve) => (finish = resolve));
  wardrik.tool({ name: "slow", input: z.object({}), execute: async () => (await finished, "Done.") });

  const arriving = next();
  const working = wardrik.work({ signal: stop.signal });
  const peer = await arriving;
  await peer.initialize();
  const running = peer.request("tools/call", { name: "slow", arguments: {} });
  await new Promise((resolve) => setTimeout(resolve, 20));

  let stopped = false;
  const stopping = wardrik.stop({ timeout: 5_000 }).then(() => (stopped = true));
  await peer.notified("notifications/tools/list_changed");
  assert.deepEqual((await peer.request("tools/list")).result.tools, []);

  const refused = await peer.request("tools/call", { name: "slow", arguments: {} });
  assert.equal(refused.error.code, -32602);
  assert.equal(stopped, false);

  finish();
  assert.deepEqual((await running).result.content, [{ type: "text", text: "Done." }]);
  await stopping;
  await working;
});

test("waits a random time up to the delay before it connects again", () => {
  const waits = Array.from({ length: 100 }, () => jitter(4_000));

  assert.ok(waits.every((wait) => wait >= 0 && wait < 4_000));
  assert.ok(new Set(waits).size > 90);
});

test("stops when its token is refused", async () => {
  const wardrik = new Wardrik({ url, token: "wardrik_wrong" });

  await assert.rejects(wardrik.work({ signal: stop.signal }), (thrown: unknown) => {
    assert.ok(thrown instanceof WardrikError);
    assert.equal(thrown.type, "unauthorized");
    return true;
  });
});

test("opens its socket again where Wardrik stops answering its pings, and aborts the calls it held", async () => {
  const wardrik = new Wardrik({ url, token: "wardrik_secret" });
  let started!: () => void;
  const running = new Promise<void>((resolve) => (started = resolve));
  let aborted!: () => void;
  const abort = new Promise<void>((resolve) => (aborted = resolve));

  wardrik.tool({
    name: "hang",
    input: z.object({}),
    run: (_args, { signal }) =>
      new Promise((resolve) => {
        signal.addEventListener("abort", () => (aborted(), resolve("stopped")));
        started();
      }),
  });

  let arriving = next();
  const working = wardrik.work({ signal: stop.signal, keepalive: 30 });
  const first = await arriving;
  await first.initialize();

  void first.request("tools/call", { name: "hang", arguments: {} });
  await running;

  arriving = next();
  first.answering = false;
  const second = await arriving;
  await abort;

  assert.deepEqual((await second.initialize()).map((tool: any) => tool.name), ["hang"]);
  stop.abort();
  await working;
});

test("answers a confirmation, refuses a denied call, and runs a confirmed call again", async () => {
  const refunds: string[] = [];
  const wardrik = new Wardrik({ url, token: "wardrik_secret" });

  wardrik.tool({
    name: "refund",
    input: z.object({ orderId: z.string(), amount: z.number() }),
    before: [
      ({ orderId, amount }, context) => {
        if (amount > 5000) context.deny("Refunds over $5,000 aren't allowed.");
        if (amount > 500) context.confirm(`Refund $${amount} on ${orderId}?`);
      },
    ],
    execute: ({ orderId }, context) => {
      refunds.push(`${orderId} ${context.id} ${context.idempotencyKey}`);
      return "Refunded.";
    },
  });

  const arriving = next();
  const working = wardrik.work({ signal: stop.signal });
  const peer = await arriving;
  await peer.initialize();

  const call = (amount: number, meta: object = {}) =>
    peer.request("tools/call", {
      name: "refund",
      arguments: { orderId: "A1", amount },
      _meta: { idempotencyKey: "call_1", ...meta },
    });

  const asked = await call(600);
  assert.equal(asked.result.isError, true);
  assert.deepEqual(asked.result._meta, { confirmation: "Refund $600 on A1?" });
  assert.deepEqual(refunds, []);

  const denied = await call(6000, { confirmed: true });
  assert.equal(denied.result.isError, true);
  assert.deepEqual(denied.result.content, [{ type: "text", text: "Refunds over $5,000 aren't allowed." }]);
  assert.equal(denied.result._meta, undefined);

  const confirmed = await call(600, { confirmed: true });
  assert.deepEqual(confirmed.result.content, [{ type: "text", text: "Refunded." }]);
  assert.deepEqual(refunds, ["A1 call_1 call_1"]);

  stop.abort();
  await working;
});

test("tells a tool the call's conversation, user and metadata", async () => {
  const seen: unknown[] = [];
  const wardrik = new Wardrik({ url, token: "wardrik_secret" });

  wardrik.tool({
    name: "whose",
    input: z.object({}),
    readOnly: true,
    run: (_args, { conversation, user, metadata, confirmed }) => {
      seen.push({ conversation, user, metadata, confirmed });
      return "ok";
    },
  });

  const arriving = next();
  const working = wardrik.work({ signal: stop.signal });
  const peer = await arriving;
  await peer.initialize();

  await peer.request("tools/call", {
    name: "whose",
    arguments: {},
    _meta: { conversation: "C1", principal: "cust_42", metadata: { account: "acct_7" } },
  });
  await peer.request("tools/call", { name: "whose", arguments: {} });

  assert.deepEqual(seen, [
    { conversation: "C1", user: "cust_42", metadata: { account: "acct_7" }, confirmed: false },
    { conversation: undefined, user: undefined, metadata: {}, confirmed: false },
  ]);

  stop.abort();
  await working;
});

test("lists no tools when none are added", async () => {
  const wardrik = new Wardrik({ url, token: "wardrik_secret", name: "shop" });
  const arriving = next();
  void wardrik.work({ signal: stop.signal });
  const peer = await arriving;

  assert.deepEqual(await peer.initialize(), []);
});
