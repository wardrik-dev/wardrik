import assert from "node:assert/strict";
import { test } from "node:test";
import { z } from "zod";
import type { ToolContext, ToolDefinition } from "../src/index.ts";
import { callTool } from "../src/testing.ts";

const input = z.object({ orderId: z.string(), amount: z.number() });
type Refund = z.infer<typeof input>;

function refundLimits({ orderId, amount }: Refund, context: ToolContext) {
  if (amount > 5_000) context.deny("Refunds over $5,000 aren't allowed.");
  if (amount > 500) context.confirm(`Refund $${amount} on ${orderId}?`);
}

const refund: ToolDefinition<typeof input> = {
  name: "refund",
  description: "Refund part of an order.",
  input,
  before: [refundLimits],
  execute: ({ orderId, amount }, context) => ({ orderId, amount, refund: context.idempotencyKey }),
};

test("the README's refund tool confirms, then refunds", async () => {
  assert.deepEqual(await callTool(refund, { orderId: "A1", amount: 600 }), {
    status: "confirm",
    message: "Refund $600 on A1?",
    labels: [],
  });
  assert.deepEqual(await callTool(refund, { orderId: "A1", amount: 600 }, { confirmed: true }), {
    status: "ok",
    value: { orderId: "A1", amount: 600, refund: "call_test" },
    labels: [],
  });
});
