import assert from "node:assert/strict";
import { createHmac, randomBytes } from "node:crypto";
import { test } from "node:test";
import { z } from "zod";
import { Wardrik, type PolicyDefinition } from "../src/index.ts";
import { callTool } from "../src/testing.ts";

const secret = `whsec_${randomBytes(24).toString("base64")}`;

function post(message: unknown): Request {
  const body = JSON.stringify(message);
  const at = Math.floor(Date.now() / 1000);
  const raw = Buffer.from(secret.slice("whsec_".length), "base64");
  const signature = createHmac("sha256", raw).update(`msg_1.${at}.${body}`).digest("base64");
  return new Request("http://shop.test/wardrik/tools", {
    method: "POST",
    headers: { "content-type": "application/json", "webhook-id": "msg_1", "webhook-timestamp": String(at), "webhook-signature": `v1,${signature}` },
    body,
  });
}

const read = (response: Response): Promise<any> => response.json();

const subscriberDeletion = {
  name: "subscriber_deletion",
  patterns: ["crm/delete_*", "crm/unsubscribe_*"],
  input: z.object({ subscriber_ids: z.array(z.number()) }),
  execute: ({ subscriber_ids }, context) => {
    if (subscriber_ids.length > 1_000) context.deny(`${context.name} deletes at most 1,000 subscribers at once.`);
    if (subscriber_ids.length > 1)
      context.confirm(`You are about to delete ${subscriber_ids.length} subscribers. Are you sure?`, { phrase: "DO IT!" });
  },
} satisfies PolicyDefinition<z.ZodObject<{ subscriber_ids: z.ZodArray<z.ZodNumber> }>>;

function build() {
  const wardrik = new Wardrik({ token: "wardrik_secret", name: "shop" });
  wardrik.policy(subscriberDeletion);
  return wardrik.handler({ secret });
}

const held = (args: object) => ({
  jsonrpc: "2.0",
  id: 1,
  method: "tools/call",
  params: { name: "subscriber_deletion", arguments: args, _meta: { tool: "crm/delete_subscriber" } },
});

test("lists the patterns a policy decides in its meta", async () => {
  const answer = await read(await build()(post({ jsonrpc: "2.0", id: 1, method: "tools/list" })));
  assert.deepEqual(answer.result.tools[0]._meta, { policy: ["crm/delete_*", "crm/unsubscribe_*"] });
});

test("sets the message and phrase of an ask, refuses a call, or keeps the ask", async () => {
  const handler = build();
  const asked = await read(await handler(post(held({ subscriber_ids: [1, 2, 3, 4], list: "news" }))));
  const refused = await read(await handler(post(held({ subscriber_ids: Array.from({ length: 1_001 }, (_, i) => i) }))));
  const kept = await read(await handler(post(held({ subscriber_ids: [1] }))));

  assert.deepEqual(asked.result._meta, {
    confirmation: "You are about to delete 4 subscribers. Are you sure?",
    phrase: "DO IT!",
  });
  assert.equal(refused.result.isError, true);
  assert.equal(refused.result.content[0].text, "crm/delete_subscriber deletes at most 1,000 subscribers at once.");
  assert.equal(kept.result.isError, undefined);
});

test("tests a policy with the held call and its phrase", async () => {
  const context = { name: "crm/delete_subscriber" };

  assert.deepEqual(await callTool(subscriberDeletion, { subscriber_ids: [1, 2] }, { context }), {
    status: "confirm",
    message: "You are about to delete 2 subscribers. Are you sure?",
    phrase: "DO IT!",
    labels: [],
  });
  assert.equal((await callTool(subscriberDeletion, { subscriber_ids: [1] })).status, "ok");
});

test("needs a pattern", () => {
  const wardrik = new Wardrik({ token: "wardrik_secret", name: "shop" });
  assert.throws(() => wardrik.policy({ ...subscriberDeletion, patterns: [] }), /at least one pattern/);
});
