import assert from "node:assert/strict";
import { afterEach, beforeEach, describe, test } from "node:test";
import { readUIMessageStream } from "ai";
import { loadUIMessages, toUIMessageStream, toUIMessageStreamResponse, type WardrikUIMessage } from "../src/ai.ts";
import { Wardrik } from "../src/index.ts";
import { event, fake, json, stream, type Fake } from "./server.ts";

let server: Fake;
let wardrik: Wardrik;

const id = "agt_01JF8X5RQ2";
const path = "/v1/agents/agt_01JF8X5RQ2/conversations/chat_1";
const run = "b".repeat(32);
const other = "c".repeat(32);
const snapshot = (cursor: string) => ({ agent: { id }, status: "waiting", pending: 0, activity: null, interrupts: [], cursor });

beforeEach(async () => {
  server = await fake();
  wardrik = new Wardrik({ url: server.url, token: "wardrik_secret" });
});

afterEach(() => server.close());

const agent = () => wardrik.agent(id, { conversation: "chat_1" });
const asked = (text: string): WardrikUIMessage => ({ id: "m1", role: "user", parts: [{ type: "text", text }] });
const completed = (content: string) => ({ message: { id: "a1", role: "assistant", parts: [{ type: "text", content }] }, status: "ok", duration_ms: 1 });
const tool = (result?: object) => ({ name: "refund", call: { id: "call_1", arguments: { amount: 40 }, ...(result ? { result } : {}) } });
const decided = { by: "person" };

const interrupt = {
  id: "int_1",
  reason: "tool_approval",
  message: "refund needs approval.",
  tool_call_id: "call_1",
  name: "refund",
  arguments: { amount: 40 },
};

const chunks = async (stream: ReadableStream) => {
  const seen: { type: string }[] = [];
  for await (const chunk of stream) seen.push(chunk);
  return seen;
};

const last = async (stream: ReadableStream, message?: WardrikUIMessage) => {
  let latest: WardrikUIMessage | undefined;
  for await (const snapshot of readUIMessageStream<WardrikUIMessage>(message ? { stream, message } : { stream })) latest = snapshot;
  return latest!;
};

describe("a person's message", () => {
  test("is sent to the agent, and the run that answers it streams as one assistant message", async () => {
    server.on("POST", path + "/messages", (_request, response) => json(response, 202, { message: { id: "m1", cursor: "c1" } }));
    server.on(
      "GET",
      path + "/events",
      stream(
        [
          event("message.created", { message: { id: "m1", role: "user", parts: [] } }, { sequence: 2, run }),
          event("run.started", { run: { id: run, message_ids: ["m1"] } }, { sequence: 3, run }),
          event("message.started", { message: { id: "a1" }, request: { model: "m" }, decided }, { run }),
          event("reasoning.delta", { message: { id: "a1" }, delta: "Checking." }, { run }),
          event("message.delta", { message: { id: "a1" }, delta: "Refunded " }, { run }),
          event("message.delta", { message: { id: "a1" }, delta: "$40." }, { run }),
          event("message.delta", { message: { id: "x" }, delta: "not mine" }, { run: other }),
          event("message.completed", completed("Refunded $40."), { sequence: 4, run }),
          event("tool_call.started", { tool: tool(), decided }, { sequence: 5, run }),
          event("tool_call.completed", { tool: tool({ ok: true }), status: "ok", replayed: false }, { sequence: 6, run }),
          event("prompts.suggested", { prompts: ["Refund another?"] }, { run }),
          event("run.completed", { run: { id: run }, messages: [] }, { sequence: 7, run }),
        ],
        { end: false },
      ),
    );

    const message = await last(toUIMessageStream(agent(), [asked("Refund order 7")]));

    assert.deepEqual(server.received[0]!.body, { id: "m1", content: "Refund order 7" });
    assert.equal(message.id, `run-${run}`);
    assert.deepEqual(
      message.parts.map((part) => [part.type, "text" in part ? part.text : "state" in part ? part.state : undefined]),
      [
        ["step-start", undefined],
        ["reasoning", "Checking."],
        ["text", "Refunded $40."],
        ["dynamic-tool", "output-available"],
        ["data-prompts", undefined],
      ],
    );
    assert.deepEqual(pick(message.parts[3]!, "toolCallId", "toolName", "input", "output"), {
      toolCallId: "tool-call_1",
      toolName: "refund",
      input: { amount: 40 },
      output: { ok: true },
    });
  });

  test("ends with a tool approval request when the run waits for a person", async () => {
    server.on("POST", path + "/messages", (_request, response) => json(response, 202, { message: { id: "m1", cursor: "c1" } }));
    server.on(
      "GET",
      path + "/events",
      stream(
        [
          event("run.started", { run: { id: run, message_ids: ["m1"] } }, { sequence: 3, run }),
          event("run.interrupted", { run: { id: run }, interrupts: [interrupt, { id: "int_2", reason: "authorization", message: "Connect Square." }] }, { sequence: 4, run }),
        ],
        { end: false },
      ),
    );

    const seen = await chunks(toUIMessageStream(agent(), [asked("Refund order 7")]));

    assert.deepEqual(seen, [
      { type: "start", messageId: `run-${run}` },
      { type: "tool-input-available", toolCallId: "tool-call_1", toolName: "refund", input: { amount: 40 }, dynamic: true },
      { type: "tool-approval-request", approvalId: "int_1", toolCallId: "tool-call_1", reason: "refund needs approval." },
      { type: "data-interrupt", id: "int_2", data: { id: "int_2", reason: "authorization", message: "Connect Square." } },
      { type: "finish", finishReason: "tool-calls" },
    ]);
  });

  test("sends a failed run as an error chunk, with the text onError gives", async () => {
    server.on("POST", path + "/messages", (_request, response) => json(response, 202, { message: { id: "m1", cursor: "c1" } }));
    server.on(
      "GET",
      path + "/events",
      stream(
        [
          event("run.started", { run: { id: run, message_ids: ["m1"] } }, { sequence: 3, run }),
          event("run.failed", { run: { id: run }, error: { type: "model", message: "The model refused the key." } }, { sequence: 4, run }),
        ],
        { end: false },
      ),
    );

    const seen = await chunks(toUIMessageStream(agent(), [asked("hi")], { onError: (error) => `Failed: ${(error as Error).message}` }));

    assert.deepEqual(seen.at(-1), { type: "error", errorText: "Failed: The model refused the key." });
  });
});

test("a call the policy refused ends in an error with the policy's reason", async () => {
  server.on("POST", path + "/messages", (_request, response) => json(response, 202, { message: { id: "m1", cursor: "c1" } }));
  server.on(
    "GET",
    path + "/events",
    stream(
      [
        event("run.started", { run: { id: run, message_ids: ["m1"] } }, { sequence: 3, run }),
        event("tool_call.denied", { tool: tool(), reason: "Refunds stop at $50.", decided: { by: "default" } }, { sequence: 4, run }),
        event("run.completed", { run: { id: run }, messages: [] }, { sequence: 5, run }),
      ],
      { end: false },
    ),
  );

  const seen = await chunks(toUIMessageStream(agent(), [asked("Refund $400")]));

  assert.deepEqual(seen.slice(1, 3), [
    { type: "tool-input-available", toolCallId: "tool-call_1", toolName: "refund", input: { amount: 40 }, dynamic: true },
    { type: "tool-output-error", toolCallId: "tool-call_1", errorText: "Refunds stop at $50.", dynamic: true },
  ]);
});

describe("answered tool approvals", () => {
  const waiting = (approved: boolean, reason?: string): WardrikUIMessage => ({
    id: `run-${run}`,
    role: "assistant",
    parts: [
      {
        type: "dynamic-tool",
        toolCallId: "tool-call_1",
        toolName: "refund",
        input: { amount: 40 },
        state: "approval-responded",
        approval: { id: "int_1", approved, ...(reason ? { reason } : {}) },
      },
    ],
  });

  test("are decided, and the run streams on into the same message", async () => {
    server.on("GET", path, (_request, response) => json(response, 200, snapshot("c5")));
    server.on("POST", path + "/interrupts/int_1/approve", (_request, response) => json(response, 200, { decisions: [{ id: "int_1", decision: "approved" }] }));
    server.on(
      "GET",
      path + "/events",
      stream(
        [
          event("run.started", { run: { id: other, message_ids: ["later"] } }, { sequence: 6, run: other }),
          event("run.resumed", { run: { id: run } }, { sequence: 7, run }),
          event("tool_call.started", { tool: tool(), decided }, { sequence: 8, run }),
          event("tool_call.completed", { tool: tool({ ok: true }), status: "ok", replayed: false }, { sequence: 9, run }),
          event("message.started", { message: { id: "a2" }, request: { model: "m" }, decided }, { run }),
          event("message.completed", { ...completed("Done."), message: { id: "a2", role: "assistant", parts: [{ type: "text", content: "Done." }] } }, { sequence: 10, run }),
          event("run.completed", { run: { id: run }, messages: [] }, { sequence: 11, run }),
        ],
        { end: false },
      ),
    );

    const message = await last(toUIMessageStream(agent(), [asked("Refund order 7"), waiting(true, "Once only.")]), waiting(true));

    assert.deepEqual(
      server.received.map((request) => [request.method, request.path, request.headers["last-event-id"]]),
      [
        ["GET", path, undefined],
        ["POST", path + "/interrupts/int_1/approve", undefined],
        ["GET", path + "/events", "c5"],
      ],
    );
    assert.deepEqual(server.received[1]!.body, { note: "Once only." });
    assert.equal(message.id, `run-${run}`);
    assert.deepEqual(
      message.parts.map((part) => [part.type, "text" in part ? part.text : "state" in part ? part.state : undefined]),
      [
        ["dynamic-tool", "output-available"],
        ["step-start", undefined],
        ["text", "Done."],
      ],
    );
  });

  test("send a denial's reason", async () => {
    server.on("GET", path, (_request, response) => json(response, 200, snapshot("c5")));
    server.on("POST", path + "/interrupts/int_1/deny", (_request, response) => json(response, 200, { decisions: [{ id: "int_1", decision: "rejected" }] }));
    server.on(
      "GET",
      path + "/events",
      stream(
        [
          event("run.resumed", { run: { id: run } }, { sequence: 7, run }),
          event("tool_call.denied", { tool: tool(), reason: "Too much.", decided: { by: "person" } }, { sequence: 8, run }),
          event("run.completed", { run: { id: run }, messages: [] }, { sequence: 9, run }),
        ],
        { end: false },
      ),
    );

    const response = toUIMessageStreamResponse(agent(), [waiting(false, "Too much.")]);
    const message = await last(response.body!.pipeThrough(sse()), waiting(false, "Too much."));

    assert.deepEqual(server.received[1]!.body, { reason: "Too much." });
    assert.equal(response.headers.get("x-vercel-ai-ui-message-stream"), "v1");
    assert.deepEqual(pick(message.parts[0]!, "state", "approval"), { state: "output-denied", approval: { id: "int_1", approved: false, reason: "Too much." } });
  });

  test("are required when the last message is the agent's", () => {
    const answered: WardrikUIMessage = { id: `run-${run}`, role: "assistant", parts: [{ type: "text", text: "Hi." }] };
    assert.throws(() => chunks(toUIMessageStream(agent(), [answered])), TypeError);
  });
});

describe("loadUIMessages", () => {
  test("loads older messages before a message's ID", async () => {
    server.on("GET", path + "/timeline", (_request, response) =>
      json(response, 200, { cursor: "c9", more: false, items: [{ id: "msg-m1", kind: "user", text: "Hello" }] }),
    );

    const older = await loadUIMessages(agent(), { limit: 50, before: "msg-m2" });

    assert.deepEqual(older, [{ id: "msg-m1", role: "user", parts: [{ type: "text", text: "Hello" }] }]);
    assert.equal(server.received.at(-1)!.path, path + "/timeline?limit=50&before=msg-m2");
  });

  test("reads the conversation, with a waiting tool call ready to approve", async () => {
    server.on("GET", path + "/timeline", (_request, response) =>
      json(response, 200, {
        cursor: "c9",
        items: [
          { id: "msg-m1", kind: "user", text: "Refund order 7" },
          {
            id: `run-${run}`,
            kind: "run",
            status: "waiting",
            steps: [
              { id: "s1", type: "thinking", text: "Checking.", live: false },
              { id: "s2", type: "text", text: "Refunding.", live: false },
              { id: "tool-call_0", type: "tool", name: "lookup", arguments: { order: 7 }, status: "ok", result: { total: 40 } },
              { id: "tool-call_1", type: "tool", name: "refund", arguments: { amount: 40 }, status: "running" },
            ],
            interrupts: [interrupt],
          },
        ],
      }),
    );

    const loaded = await loadUIMessages(agent());
    assert.equal(server.received.at(-1)!.path, path + "/timeline?limit=20");

    assert.deepEqual(loaded, [
      { id: "msg-m1", role: "user", parts: [{ type: "text", text: "Refund order 7" }] },
      {
        id: `run-${run}`,
        role: "assistant",
        parts: [
          { type: "reasoning", text: "Checking.", state: "done" },
          { type: "text", text: "Refunding.", state: "done" },
          { type: "dynamic-tool", toolCallId: "tool-call_0", toolName: "lookup", input: { order: 7 }, state: "output-available", output: { total: 40 } },
          {
            type: "dynamic-tool",
            toolCallId: "tool-call_1",
            toolName: "refund",
            input: { amount: 40 },
            state: "approval-requested",
            approval: { id: "int_1", requestReason: "refund needs approval." },
          },
        ],
      },
    ]);
  });
});

function pick(part: object, ...keys: string[]) {
  return Object.fromEntries(Object.entries(part).filter(([key]) => keys.includes(key)));
}

function sse(): TransformStream<Uint8Array, unknown> {
  let buffer = "";
  const decoder = new TextDecoder();

  return new TransformStream({
    transform(bytes, controller) {
      buffer += decoder.decode(bytes, { stream: true });
      const frames = buffer.split("\n\n");
      buffer = frames.pop() ?? "";

      for (const frame of frames) {
        const data = frame.replace(/^data: /, "");
        if (data !== "[DONE]") controller.enqueue(JSON.parse(data));
      }
    },
  });
}

test("narrow data parts by type", () => {
  const part = { type: "data-interrupt", id: "int_2", data: { id: "int_2", reason: "authorization", message: "Connect Square." } } as WardrikUIMessage["parts"][number];
  if (part.type === "data-interrupt") assert.equal(part.data.message, "Connect Square.");
});
