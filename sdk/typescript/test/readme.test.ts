import assert from "node:assert/strict";
import { test } from "node:test";
import { z } from "zod";
import type { ToolDefinition } from "../src/index.ts";
import { callTool } from "../src/testing.ts";

const input = z.object({ orderId: z.string(), amount: z.number() });

const refund: ToolDefinition<typeof input> = {
  name: "refund",
  description: "Refund part of an order.",
  input,
  check: ({ orderId, amount }, { deny, confirm }) => {
    if (amount > 5_000) deny("Refunds over $5,000 aren't allowed.");
    if (amount > 500) confirm(`Refund $${amount} on ${orderId}?`);
  },
  run: ({ orderId, amount }, { idempotencyKey }) => ({ orderId, amount, refund: idempotencyKey }),
};

test("the README's refund tool confirms, then refunds", async () => {
  assert.deepEqual(await callTool(refund, { orderId: "A1", amount: 600 }), {
    status: "confirm",
    message: "Refund $600 on A1?",
  });
  assert.deepEqual(await callTool(refund, { orderId: "A1", amount: 600 }, { confirmed: true }), {
    status: "ok",
    value: { orderId: "A1", amount: 600, refund: "call_test" },
  });
});
