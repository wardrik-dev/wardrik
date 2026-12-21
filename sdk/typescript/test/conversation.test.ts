import assert from "node:assert/strict";
import { test } from "node:test";
import { newConversationId } from "../src/index.ts";

test("newConversationId makes a new ID each time, in the daemon's form", () => {
  const ids = new Set(Array.from({ length: 100 }, () => newConversationId()));

  assert.equal(ids.size, 100);
  for (const id of ids) assert.match(id, /^conv_[a-z2-7]{16}$/);
});
