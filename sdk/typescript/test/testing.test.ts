import assert from "node:assert/strict";
import { test } from "node:test";
import { z } from "zod";
import type { ToolContext, ToolDefinition } from "../src/index.ts";
import { callTool } from "../src/testing.ts";

const refunds: { orderId: string; account: unknown }[] = [];

const seen: string[] = [];

function recordCall(_args: unknown, context: ToolContext) {
  seen.push(context.id ?? "none");
}

function refundLimits({ orderId, amount }: { orderId: string; amount: number }, context: ToolContext) {
  if (amount > 5000) context.deny("Refunds over $5,000 aren't allowed.");
  if (amount > 500) context.confirm(`Refund $${amount} on ${orderId}?`);
}

const refund = {
  name: "refund",
  input: z.object({ orderId: z.string(), amount: z.number() }),
  before: [recordCall, refundLimits],
  execute: ({ orderId }, context) => {
    refunds.push({ orderId, account: context.metadata["account"] });
    return { refunded: orderId };
  },
} satisfies ToolDefinition<z.ZodObject<{ orderId: z.ZodString; amount: z.ZodNumber }>>;

test("callTool says what a call came to: a confirmation, a denial, a result or a failure", async () => {
  assert.deepEqual(await callTool(refund, { orderId: "A1", amount: 600 }), {
    status: "confirm",
    message: "Refund $600 on A1?",
    labels: [],
  });
  assert.deepEqual(await callTool(refund, { orderId: "A1", amount: 6000 }, { confirmed: true }), {
    status: "denied",
    reason: "Refunds over $5,000 aren't allowed.",
    labels: [],
  });
  assert.deepEqual(refunds, []);

  const confirmed = await callTool(
    refund,
    { orderId: "A1", amount: 600 },
    { confirmed: true, context: { user: "acme/@cust_42", metadata: { account: "acct_7" } } },
  );
  assert.deepEqual(confirmed, { status: "ok", value: { refunded: "A1" }, labels: [] });
  assert.deepEqual(refunds, [{ orderId: "A1", account: "acct_7" }]);
  assert.deepEqual(seen, ["call_test", "call_test", "call_test"]);

  const invalid = await callTool(refund, { orderId: "A1", amount: "lots" as unknown as number });
  assert.equal(invalid.status, "failed");
});

test("callTool runs a tool that names its function run, and refuses a tool with both", async () => {
  const input = z.object({});
  assert.deepEqual(await callTool({ name: "old", input, run: () => "ran" }, {}), {
    status: "ok",
    value: "ran",
    labels: [],
  });
  const both = { name: "both", input, execute: () => "a", run: () => "b" } as unknown as ToolDefinition<typeof input>;
  await assert.rejects(callTool(both, {}), /has both execute and run\. Keep execute\./);
});

test("callTool gives the labels that a call put on its result", async () => {
  const readEmail = {
    name: "read_email",
    input: z.object({ id: z.string() }),
    readOnly: true,
    execute: ({ id }, context) => {
      if (id === "from-customer") context.label("outside");
      return "An email.";
    },
  } satisfies ToolDefinition<z.ZodObject<{ id: z.ZodString }>>;

  assert.deepEqual(await callTool(readEmail, { id: "from-customer" }), {
    status: "ok",
    value: "An email.",
    labels: ["outside"],
  });
  assert.deepEqual((await callTool(readEmail, { id: "from-team" })).labels, []);
});
