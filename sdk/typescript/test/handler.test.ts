import assert from "node:assert/strict";
import { createHmac, randomBytes } from "node:crypto";
import { test } from "node:test";
import { z } from "zod";
import { Wardrik, type ToolContext } from "../src/index.ts";

const secret = `whsec_${randomBytes(24).toString("base64")}`;
const old = `whsec_${randomBytes(24).toString("base64")}`;

function sign(body: string, key: string, at = Math.floor(Date.now() / 1000), id = "msg_1"): Record<string, string> {
  const raw = Buffer.from(key.slice("whsec_".length), "base64");
  const signature = createHmac("sha256", raw).update(`${id}.${at}.${body}`).digest("base64");
  return { "webhook-id": id, "webhook-timestamp": String(at), "webhook-signature": `v1,${signature}` };
}

function post(message: unknown, headers: (body: string) => Record<string, string> = (body) => sign(body, secret)): Request {
  const body = JSON.stringify(message);
  return new Request("http://shop.test/wardrik/tools", {
    method: "POST",
    headers: { "content-type": "application/json", ...headers(body) },
    body,
  });
}

const read = (response: Response): Promise<any> => response.json();

function refundLimits({ amount }: { orderId: string; amount: number }, context: ToolContext) {
  if (amount > 5_000) context.deny("Refunds over $5,000 aren't allowed.");
  if (amount > 500) context.confirm(`Refund $${amount}?`);
}

function build(secretOption: string | string[] = secret) {
  const wardrik = new Wardrik({ token: "wardrik_secret", name: "shop" });
  wardrik.tool({
    name: "refund",
    description: "Refund part of an order.",
    input: z.object({ orderId: z.string(), amount: z.number() }),
    idempotent: true,
    before: [refundLimits],
    execute: ({ orderId, amount }, context) => ({
      orderId,
      amount,
      key: context.idempotencyKey,
      agent: context.agent,
      user: context.user,
      metadata: context.metadata,
    }),
  });
  return wardrik.handler({ secret: secretOption });
}

const call = (args: object, meta: object = {}) => ({
  jsonrpc: "2.0",
  id: 7,
  method: "tools/call",
  params: { name: "refund", arguments: args, _meta: { idempotencyKey: "call_1", ...meta } },
});

test("lists its tools for a signed request", async () => {
  const response = await build()(post({ jsonrpc: "2.0", id: 1, method: "tools/list" }));
  assert.equal(response.status, 200);
  assert.equal(response.headers.get("content-type"), "application/json");
  const answer = await read(response);
  assert.equal(answer.id, 1);
  assert.deepEqual(
    answer.result.tools.map((tool: { name: string }) => tool.name),
    ["refund"],
  );
  assert.equal(answer.result.tools[0].annotations.idempotentHint, true);
});

test("runs a call with what _meta says", async () => {
  const response = await build()(
    post(call({ orderId: "A1", amount: 20 }, { agent: "agt_1", principal: "cust_42", metadata: { plan: "pro" } })),
  );
  const answer = await read(response);
  assert.equal(answer.id, 7);
  assert.deepEqual(answer.result.structuredContent, {
    orderId: "A1",
    amount: 20,
    key: "call_1",
    agent: "agt_1",
    user: "cust_42",
    metadata: { plan: "pro" },
  });
});

test("answers a confirmation, refuses a denied call, and runs a confirmed call again", async () => {
  const handle = build();

  const confirm = await read(await handle(post(call({ orderId: "A1", amount: 600 }))));
  assert.equal(confirm.result.isError, true);
  assert.deepEqual(confirm.result._meta, { confirmation: "Refund $600?" });

  const confirmed = await read(await handle(post(call({ orderId: "A1", amount: 600 }, { confirmed: true }))));
  assert.equal(confirmed.result.structuredContent.amount, 600);

  const denied = await read(await handle(post(call({ orderId: "A1", amount: 9_000 }))));
  assert.equal(denied.result.isError, true);
  assert.equal(denied.result.content[0].text, "Refunds over $5,000 aren't allowed.");
});

test("answers an unknown tool and an unknown method with JSON-RPC errors", async () => {
  const handle = build();
  const missing = await read(await handle(post({ jsonrpc: "2.0", id: 2, method: "tools/call", params: { name: "nope", arguments: {} } })));
  assert.equal(missing.error.code, -32602);

  const unknown = await read(await handle(post({ jsonrpc: "2.0", id: 3, method: "resources/list" })));
  assert.equal(unknown.error.code, -32601);
});

test("refuses a body that isn't one JSON-RPC message", async () => {
  const handle = build();
  const broken = await handle(
    new Request("http://shop.test/", { method: "POST", headers: sign("{", secret), body: "{" }),
  );
  assert.equal(broken.status, 400);
  assert.equal((await read(broken)).error.code, -32700);

  const batch = await handle(post([{ jsonrpc: "2.0", id: 1, method: "tools/list" }]));
  assert.equal(batch.status, 400);
  assert.equal((await read(batch)).error.code, -32600);
});

test("accepts a notification with no answer", async () => {
  const response = await build()(post({ jsonrpc: "2.0", method: "notifications/initialized" }));
  assert.equal(response.status, 202);
  assert.equal(await response.text(), "");
});

test("refuses a request with a wrong, missing or old signature", async () => {
  const handle = build();
  const list = { jsonrpc: "2.0", id: 1, method: "tools/list" };
  const other = `whsec_${randomBytes(24).toString("base64")}`;

  assert.equal((await handle(post(list, (body) => sign(body, other)))).status, 401);
  assert.equal((await handle(post(list, () => ({})))).status, 401);
  const stale = Math.floor(Date.now() / 1000) - 6 * 60;
  assert.equal((await handle(post(list, (body) => sign(body, secret, stale)))).status, 401);

  const tampered = post(list, () => sign(JSON.stringify({ ...list, id: 2 }), secret));
  assert.equal((await handle(tampered)).status, 401);
});

test("accepts a request signed with any of its secrets while they rotate", async () => {
  const handle = build([secret, old]);
  const list = { jsonrpc: "2.0", id: 1, method: "tools/list" };
  assert.equal((await handle(post(list, (body) => sign(body, old)))).status, 200);

  const both = (body: string) => {
    const signed = sign(body, secret);
    const other = sign(body, `whsec_${randomBytes(24).toString("base64")}`);
    return { ...signed, "webhook-signature": `${other["webhook-signature"]} ${signed["webhook-signature"]}` };
  };
  assert.equal((await build()(post(list, both))).status, 200);
});

test("refuses any method but POST", async () => {
  const response = await build()(new Request("http://shop.test/", { method: "GET" }));
  assert.equal(response.status, 405);
  assert.equal(response.headers.get("allow"), "POST");
});

test("reads its secret from WARDRIK_WORKER_SECRET, and needs one", async () => {
  const wardrik = new Wardrik({ token: "wardrik_secret" });
  process.env.WARDRIK_WORKER_SECRET = secret;
  try {
    const handle = wardrik.handler();
    assert.equal((await handle(post({ jsonrpc: "2.0", id: 1, method: "tools/list" }))).status, 200);
    delete process.env.WARDRIK_WORKER_SECRET;
    assert.throws(() => wardrik.handler(), TypeError);
  } finally {
    delete process.env.WARDRIK_WORKER_SECRET;
  }
});

test("lists no tools when none are added", async () => {
  const handle = new Wardrik({ token: "wardrik_secret" }).handler({ secret });
  const answer = await read(await handle(post({ jsonrpc: "2.0", id: 1, method: "tools/list" })));
  assert.deepEqual(answer.result, { tools: [] });
});
