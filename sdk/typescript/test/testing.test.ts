import assert from "node:assert/strict";
import { test } from "node:test";
import { z } from "zod";
import type { ToolDefinition } from "../src/index.ts";
import { callTool } from "../src/testing.ts";

const refunds: { orderId: string; account: unknown }[] = [];

const refund = {
  name: "refund",
  input: z.object({ orderId: z.string(), amount: z.number() }),
  check: ({ orderId, amount }, { deny, confirm }) => {
    if (amount > 5000) deny("Refunds over $5,000 aren't allowed.");
    if (amount > 500) confirm(`Refund $${amount} on ${orderId}?`);
  },
  run: ({ orderId }, { metadata }) => {
    refunds.push({ orderId, account: metadata["account"] });
    return { refunded: orderId };
  },
} satisfies ToolDefinition<z.ZodObject<{ orderId: z.ZodString; amount: z.ZodNumber }>>;

test("callTool says what a call came to: a confirmation, a denial, a result or a failure", async () => {
  assert.deepEqual(await callTool(refund, { orderId: "A1", amount: 600 }), {
    status: "confirm",
    message: "Refund $600 on A1?",
  });
  assert.deepEqual(await callTool(refund, { orderId: "A1", amount: 6000 }, { confirmed: true }), {
    status: "denied",
    reason: "Refunds over $5,000 aren't allowed.",
  });
  assert.deepEqual(refunds, []);

  const confirmed = await callTool(
    refund,
    { orderId: "A1", amount: 600 },
    { confirmed: true, context: { user: "acme/@cust_42", metadata: { account: "acct_7" } } },
  );
  assert.deepEqual(confirmed, { status: "ok", value: { refunded: "A1" } });
  assert.deepEqual(refunds, [{ orderId: "A1", account: "acct_7" }]);

  const invalid = await callTool(refund, { orderId: "A1", amount: "lots" as unknown as number });
  assert.equal(invalid.status, "failed");
});
