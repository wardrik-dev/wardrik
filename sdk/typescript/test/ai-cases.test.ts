// Runs the cases that the TypeScript and Python SDKs share, from ../../fixtures/ai-sdk.json. The AI
// SDK checks each expected chunk and message here, so the Python SDK's output is checked as well.
//
//   node --test test/ai-cases.test.ts            # checks the cases
//   UPDATE=1 node --test test/ai-cases.test.ts   # writes what this SDK gives as the expected output

import assert from "node:assert/strict";
import { readFileSync, writeFileSync } from "node:fs";
import { after, afterEach, beforeEach, describe, test } from "node:test";
import { asSchema, uiMessageChunkSchema, validateUIMessages } from "ai";
import { loadUIMessages, toUIMessageStreamResponse, type WardrikUIMessage } from "../src/ai.ts";
import { Wardrik } from "../src/index.ts";
import { event, fake, json, stream, type Fake } from "./server.ts";

interface Case {
  name: string;
  messages: WardrikUIMessage[];
  /** The method, the path after the conversation's, and the body of each request before the stream's. */
  requests: [string, string, unknown][];
  events: { type: string; data: object; run: string; sequence?: number }[];
  chunks: unknown[];
}

const file = new URL("../../fixtures/ai-sdk.json", import.meta.url);
const cases: { streams: Case[]; timelines: { name: string; timeline: object; messages: WardrikUIMessage[] }[] } = JSON.parse(readFileSync(file, "utf8"));

const path = "/v1/agents/agt_1/conversations/chat_1";
const update = process.env.UPDATE !== undefined;
let server: Fake;

beforeEach(async () => {
  server = await fake();
});

afterEach(() => server.close());

after(() => {
  if (update) writeFileSync(file, JSON.stringify(cases, null, 2) + "\n");
});

const agent = () => new Wardrik({ url: server.url, token: "wdk_secret" }).agent("agt_1", { conversation: "chat_1" });

describe("useChat gets", () => {
  for (const each of cases.streams) {
    test(each.name, async () => {
      for (const [method, suffix] of each.requests) {
        server.on(method, path + suffix, (_request, response) => json(response, 200, { message: { id: "m1", cursor: "c1" }, decisions: [], cursor: "c1" }));
      }
      server.on("GET", path + "/events", stream(each.events.map(({ type, data, ...options }) => event(type, data, options)), { end: false }));

      const frames = (await toUIMessageStreamResponse(agent(), each.messages).text()).split("\n\n");
      assert.deepEqual(frames.slice(-2), ["data: [DONE]", ""]);
      const chunks = frames.slice(0, -2).map((frame) => JSON.parse(frame.replace(/^data: /, "")));
      if (update) each.chunks = chunks;

      assert.deepEqual(chunks, each.chunks);
      for (const chunk of chunks) {
        const checked = await asSchema(uiMessageChunkSchema).validate!(chunk);
        assert.ok(checked.success, JSON.stringify(chunk));
      }
      assert.deepEqual(
        server.received.slice(0, -1).map((request) => [request.method, request.path.slice(path.length), request.body ?? null]),
        each.requests,
      );
    });
  }
});

describe("a page loads", () => {
  for (const each of cases.timelines) {
    test(each.name, async () => {
      server.on("GET", path + "/timeline", (_request, response) => json(response, 200, each.timeline));
      const messages = await loadUIMessages(agent());
      if (update) each.messages = messages;

      assert.deepEqual(messages, each.messages);
      await validateUIMessages({ messages });
    });
  }
});
