import assert from "node:assert/strict";
import { createHmac } from "node:crypto";
import { test } from "node:test";
import { Wardrik } from "../src/index.ts";

const secret = "whsec_" + Buffer.from("a broker's secret, 32 bytes long").toString("base64");

// Signs a body as the deployment signs its broker requests.
function signed(body: object, key = secret, timestamp = Math.floor(Date.now() / 1000)): Request {
  const text = JSON.stringify(body);
  const id = "msg_1";
  const mac = createHmac("sha256", Buffer.from(key.slice(6), "base64"))
    .update(`${id}.${timestamp}.${text}`)
    .digest("base64");

  return new Request("https://app.test/wardrik", {
    method: "POST",
    body: text,
    headers: { "webhook-id": id, "webhook-timestamp": String(timestamp), "webhook-signature": `v1,${mac}` },
  });
}

const wardrik = new Wardrik({ url: "http://127.0.0.1:4747", token: "wardrik_secret" });

wardrik.rule("refunds", (call) =>
  Number(call.call.arguments["amount"]) > 10_000 ? { effect: "deny", message: "Finance only." } : { effect: "allow" },
);

const endpoint = wardrik.endpoint({
  secret,
  credentials: (request) => (request.credential === "gmail" ? { token: "ya29", expires_in: 3600 } : { error: "No." }),
});

const decide = {
  type: "decide",
  app_rule: "refunds",
  call: { id: "call_1", name: "stripe/create_refund", arguments: { amount: 12_000 } },
  agent: "acme/triage",
  labels: [],
};

test("answers an app rule and a credential request that the deployment signed", async () => {
  const decided = await endpoint(signed(decide));
  assert.equal(decided.status, 200);
  assert.deepEqual(await decided.json(), { effect: "deny", message: "Finance only." });

  const credential = { type: "credential", credential: "gmail", principal: "acme/@maria", agent: "a", call: null, refused: false };
  assert.deepEqual(await (await endpoint(signed(credential))).json(), { token: "ya29", expires_in: 3600 });
});

test("refuses a request that the secret didn't sign, or signed too long ago", async () => {
  const other = "whsec_" + Buffer.from("another secret, also 32 bytes!!").toString("base64");
  assert.equal((await endpoint(signed(decide, other))).status, 401);
  assert.equal((await endpoint(signed(decide, secret, Math.floor(Date.now() / 1000) - 600))).status, 401);
});

test("answers 500 when an app rule throws, and 404 for what it doesn't answer", async () => {
  const unknown = await endpoint(signed({ ...decide, app_rule: "payouts" }));
  assert.equal(unknown.status, 500);
  assert.deepEqual(await unknown.json(), { error: "This process has no app rule payouts" });

  assert.equal((await endpoint(signed({ type: "servers" }))).status, 404);
});
