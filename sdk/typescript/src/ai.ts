/**
 * Connects a Wardrik agent to the `useChat` hook of the AI SDK, version 7.
 *
 * A route in your app answers `useChat` with `toUIMessageStreamResponse`, and the page loads the
 * conversation's history with `loadUIMessages`. The agent's replies, reasoning and tool calls
 * stream into the chat as AI SDK message parts. A tool call that waits for approval appears in the
 * chat, and the person approves it or denies it there.
 *
 * [Chat with the AI SDK](https://docs.wardrik.tech/build/ai-sdk/) builds a Next.js app with this
 * module, step by step.
 *
 * @packageDocumentation
 */

import { createUIMessageStream, createUIMessageStreamResponse } from "ai";
import type { UIMessage, UIMessageChunk } from "ai";
import { runOf, type Agent } from "./agent.ts";
import type { Interrupt, Timeline, Tool, WardrikEvent } from "./protocol.ts";

/** The data parts that an agent's messages can contain, by name. */
export type WardrikDataParts = {
  /** Questions that the person might ask next. The agent suggests them with a `wardrik.prompts.suggested` event. */
  prompts: { prompts: string[] };
  /** Something other than a tool approval that the run waits for, such as an account for the person to connect. */
  interrupt: Interrupt;
};

/** A message in an agent's conversation. Pass this type to `useChat`, as `useChat<WardrikUIMessage>()`. */
export type WardrikUIMessage = UIMessage<unknown, WardrikDataParts>;

type Chunk = UIMessageChunk<unknown, WardrikDataParts>;
type Part = WardrikUIMessage["parts"][number];
type TimelineRun = Extract<Timeline["items"][number], { kind: "run" }>;
type TimelineStep = TimelineRun["steps"][number];

/** Options for `toUIMessageStream` and `toUIMessageStreamResponse`. */
export interface ChatStreamOptions {
  /** An abort signal that stops the stream, such as the `signal` of the route's request. */
  signal?: AbortSignal | undefined;
  /**
   * A function that turns an error into the text that the browser shows. By default, the AI SDK
   * hides the error's text and shows a general message instead.
   */
  onError?: ((error: unknown) => string) | undefined;
}

interface Decision {
  id: string;
  approved: boolean;
  reason: string | undefined;
}

const ends = new Set(["wardrik.run.completed", "wardrik.run.failed", "wardrik.run.cancelled", "wardrik.run.interrupted"]);

const messageId = (run: string) => `run-${run}`;
const toolCallId = (call: string) => `tool-${call}`;

/**
 * Answers a request from `useChat` for `agent`, as an AI SDK UI message stream.
 *
 * - When the last message is from the person, this function sends that message to the agent.
 *   The stream then follows the run that answers the message.
 * - When the last message is from the agent and the person has answered the agent's approval
 *   requests, this function approves or denies each tool call. The stream then follows the run as
 *   it continues. On an approval, the answer's `reason` is sent to the model as a note. On a
 *   denial, the answer's `reason` is sent to the model as the reason for the denial.
 *
 * The agent keeps the conversation's history, so this function reads only the last message.
 *
 * The stream ends when the run ends, or when the run waits for a person:
 *
 * - A tool call that waits for approval is sent as a `tool-approval-request` chunk.
 * - A wait for anything other than a tool approval is sent as a `data-interrupt` part.
 * - A tool call that a person denied ends in the `output-denied` state.
 * - A tool call that the policy refused ends in the `output-error` state, with the policy's reason
 *   as the error's text.
 * - A failed run, or a failed request to Wardrik, ends the stream with an `error` chunk. The
 *   `onError` option sets the chunk's text.
 *
 * ```ts
 * export async function POST(request: Request) {
 *   const { id, messages } = await request.json();
 *   const agent = wardrik.agent(process.env.WARDRIK_AGENT!, { conversation: id });
 *   return toUIMessageStreamResponse(agent, messages, { signal: request.signal });
 * }
 * ```
 */
export function toUIMessageStream(
  agent: Agent,
  messages: WardrikUIMessage[],
  options: ChatStreamOptions = {},
): ReadableStream<Chunk> {
  const events = follow(agent, messages, options.signal);
  const onError = options.onError === undefined ? {} : { onError: options.onError };

  return createUIMessageStream<WardrikUIMessage>({
    execute: ({ writer }) => write(events, (chunk) => writer.write(chunk)),
    ...onError,
  });
}

/** Works like `toUIMessageStream`, and returns the stream as a `Response` for a route handler to return. */
export function toUIMessageStreamResponse(
  agent: Agent,
  messages: WardrikUIMessage[],
  options: ChatStreamOptions = {},
): Response {
  const stream = toUIMessageStream(agent, messages, options);
  return createUIMessageStreamResponse({ stream });
}

/** Options for `loadUIMessages`. */
export interface LoadUIMessagesOptions {
  /** The most messages to load. Defaults to 20. */
  limit?: number | undefined;
  /** Load the messages before the message with this ID, to load older messages. */
  before?: string | undefined;
  signal?: AbortSignal | undefined;
}

/**
 * Reads the newest 20 messages of the conversation of `agent` as messages for `useChat`, oldest
 * first. Pass the messages to `useChat` as its `messages` option, so that a reload shows the
 * conversation's history. `limit` sets how many messages to load.
 *
 * To load older messages, such as when the person scrolls up, pass the ID of the first message
 * you have as `before`. If the conversation has no older messages, the list is empty.
 *
 * When a run waits for a tool approval, the tool call's part is in the `approval-requested` state.
 * The person can answer the tool call after a reload, in the same way as before the reload.
 *
 * ```ts
 * const agent = wardrik.agent(process.env.WARDRIK_AGENT!, { conversation: id });
 * const messages = await loadUIMessages(agent);
 * const older = await loadUIMessages(agent, { before: messages[0]?.id });
 * ```
 */
export async function loadUIMessages(agent: Agent, options: LoadUIMessagesOptions = {}): Promise<WardrikUIMessage[]> {
  const timeline = await agent.timeline({ limit: options.limit, before: options.before }, { signal: options.signal });
  return timeline.items.map((item) => (item.kind === "user" ? userMessage(item.id, item.text) : runMessage(item)));
}

function follow(agent: Agent, messages: WardrikUIMessage[], signal: AbortSignal | undefined): AsyncIterable<WardrikEvent> {
  const last = messages.at(-1);

  switch (last?.role) {
    case "user":
      return agent.stream({ id: last.id, content: textOf(last) }, { signal });
    case "assistant":
      return resume(agent, decisionsIn(last), signal);
    default:
      throw new TypeError("The last message must be the person's, or the agent's with answered tool approvals.");
  }
}

function decisionsIn(message: WardrikUIMessage): Decision[] {
  const decisions = message.parts.flatMap((part) =>
    "approval" in part && part.state === "approval-responded"
      ? [{ id: part.approval.id, approved: part.approval.approved, reason: part.approval.reason }]
      : [],
  );

  if (decisions.length === 0) throw new TypeError("The agent's last message has no answered tool approvals.");
  return decisions;
}

async function* resume(agent: Agent, decisions: Decision[], signal: AbortSignal | undefined): AsyncGenerator<WardrikEvent> {
  const { cursor } = await agent.read({ signal });
  for (const decision of decisions) await decide(agent, decision, signal);

  let run: string | undefined;

  for await (const event of agent.streamEvents({ after: cursor }, { signal })) {
    if (run === undefined && event.type === "wardrik.run.resumed") run = runOf(event);
    if (run === undefined || runOf(event) !== run) continue;

    yield event;
  }
}

function decide(agent: Agent, decision: Decision, signal: AbortSignal | undefined) {
  return decision.approved ? approve(agent, decision, signal) : deny(agent, decision, signal);
}

function approve(agent: Agent, decision: Decision, signal: AbortSignal | undefined) {
  const input = decision.reason === undefined ? {} : { note: decision.reason };
  return agent.approve(decision.id, input, { signal });
}

function deny(agent: Agent, decision: Decision, signal: AbortSignal | undefined) {
  const input = decision.reason === undefined ? {} : { reason: decision.reason };
  return agent.deny(decision.id, input, { signal });
}

function textOf(message: WardrikUIMessage): string {
  return message.parts.flatMap((part) => (part.type === "text" ? [part.text] : [])).join("\n");
}

async function write(events: AsyncIterable<WardrikEvent>, emit: (chunk: Chunk) => void): Promise<void> {
  const writer = new ChunkWriter(emit);

  for await (const event of events) {
    writer.write(event);
    if (ends.has(event.type)) return;
  }
}

class ChunkWriter {
  readonly #emit: (chunk: Chunk) => void;
  #started = false;
  #text = new Set<string>();
  #reasoning = new Set<string>();
  #open = new Set<string>();
  #tools = new Set<string>();
  #denied = new Set<string>();

  constructor(emit: (chunk: Chunk) => void) {
    this.#emit = emit;
  }

  write(event: WardrikEvent): void {
    switch (event.type) {
      case "wardrik.run.started":
      case "wardrik.run.resumed":
        return this.#start(event.data.run.id);
      case "wardrik.message.started":
        return this.#emit({ type: "start-step" });
      case "wardrik.reasoning.delta":
        return this.#delta("reasoning", event.data.message.id, event.data.delta);
      case "wardrik.message.delta":
        return this.#delta("text", event.data.message.id, event.data.delta);
      case "wardrik.message.retrying":
        return this.#reset();
      case "wardrik.message.completed":
        return this.#complete(event.data.message);
      case "wardrik.tool_call.started":
        return this.#input(event.data.tool.call.id, event.data.tool.name, event.data.tool.call.arguments);
      case "wardrik.tool_call.completed":
        this.#show(event.data.tool);
        if (!this.#denied.has(event.data.tool.call.id)) this.#output(event);
        return;
      case "wardrik.tool_call.denied":
        this.#show(event.data.tool);
        return this.#deny(event.data.tool.call.id, event.data.reason, event.data.decided.by);
      case "wardrik.prompts.suggested":
        return this.#emit({ type: "data-prompts", data: { prompts: event.data.prompts } });
      case "wardrik.run.interrupted":
        return this.#wait(event.data.interrupts);
      case "wardrik.run.completed":
        return this.#emit({ type: "finish", finishReason: "stop" });
      case "wardrik.run.failed":
        throw new Error(event.data.error.message);
      case "wardrik.run.cancelled":
        return this.#emit({ type: "abort", reason: "The run was cancelled." });
    }
  }

  #start(run: string): void {
    if (this.#started) return;
    this.#started = true;
    this.#emit({ type: "start", messageId: messageId(run) });
  }

  #delta(kind: "text" | "reasoning", message: string, delta: string): void {
    const id = `${kind}-${message}`;
    const seen = kind === "text" ? this.#text : this.#reasoning;

    if (kind === "text") this.#endReasoning(message);
    if (!seen.has(message)) this.#emit({ type: `${kind}-start`, id });

    seen.add(message);
    this.#open.add(id);
    this.#emit({ type: `${kind}-delta`, id, delta });
  }

  #endReasoning(message: string): void {
    const id = `reasoning-${message}`;
    if (!this.#open.delete(id)) return;
    this.#emit({ type: "reasoning-end", id });
  }

  #complete(message: { id?: string; parts: { type: string; content?: string }[] }): void {
    const id = message.id ?? "";
    const text = message.parts.flatMap((part) => (part.type === "text" ? [part.content ?? ""] : [])).join("");

    if (!this.#text.has(id) && text !== "") this.#delta("text", id, text);
    this.#endReasoning(id);
    if (this.#open.delete(`text-${id}`)) this.#emit({ type: "text-end", id: `text-${id}` });
    this.#emit({ type: "finish-step" });
  }

  #reset(): void {
    this.#open.clear();
    this.#text.clear();
    this.#reasoning.clear();
    this.#emit({ type: "reset-step" });
  }

  #show(tool: Tool): void {
    if (!this.#tools.has(tool.call.id)) this.#input(tool.call.id, tool.name, tool.call.arguments);
  }

  #input(call: string, name: string, input: unknown): void {
    this.#tools.add(call);
    this.#emit({ type: "tool-input-available", toolCallId: toolCallId(call), toolName: name, input: input ?? {}, dynamic: true });
  }

  #output(event: Extract<WardrikEvent, { type: "wardrik.tool_call.completed" }>): void {
    const id = toolCallId(event.data.tool.call.id);

    if (event.data.status === "ok") {
      this.#emit({ type: "tool-output-available", toolCallId: id, output: event.data.tool.call.result ?? null, dynamic: true });
    } else {
      this.#emit({ type: "tool-output-error", toolCallId: id, errorText: event.data.error?.message ?? "The tool call failed.", dynamic: true });
    }
  }

  /** Ends the call. The server also completes a denied call, as an error, which the chat doesn't show. */
  #deny(call: string, reason: string, by: string): void {
    this.#denied.add(call);

    if (by === "person") {
      this.#emit({ type: "tool-output-denied", toolCallId: toolCallId(call) });
    } else {
      this.#emit({ type: "tool-output-error", toolCallId: toolCallId(call), errorText: reason, dynamic: true });
    }
  }

  #wait(interrupts: Interrupt[]): void {
    for (const interrupt of interrupts) this.#ask(interrupt);
    this.#emit({ type: "finish", finishReason: "tool-calls" });
  }

  #ask(interrupt: Interrupt): void {
    if (interrupt.tool_call_id === undefined || interrupt.name === undefined) {
      this.#emit({ type: "data-interrupt", id: interrupt.id, data: interrupt });
      return;
    }

    if (!this.#tools.has(interrupt.tool_call_id)) this.#input(interrupt.tool_call_id, interrupt.name, interrupt.arguments);

    this.#emit({
      type: "tool-approval-request",
      approvalId: interrupt.id,
      toolCallId: toolCallId(interrupt.tool_call_id),
      reason: interrupt.message,
    });
  }
}

function userMessage(id: string, text: string): WardrikUIMessage {
  return { id, role: "user", parts: [{ type: "text", text }] };
}

function runMessage(run: TimelineRun): WardrikUIMessage {
  const parts = run.steps.flatMap(stepParts);
  const waiting = (run.interrupts ?? []).map((interrupt) => waitPart(interrupt, parts));

  return { id: run.id, role: "assistant", parts: [...parts.filter((part) => !replaced(part, waiting)), ...waiting] };
}

function stepParts(step: TimelineStep): Part[] {
  const state = "live" in step && step.live ? "streaming" : "done";

  switch (step.type) {
    case "thinking":
      return [{ type: "reasoning", text: step.text, state }];
    case "text":
      return [{ type: "text", text: step.text, state }];
    case "tool":
      return [toolPart(step)];
    case "subagent":
    case "decision":
      return [];
  }
}

function toolPart(step: Extract<TimelineStep, { type: "tool" }>): Part {
  const base = { type: "dynamic-tool" as const, toolCallId: step.id, toolName: step.name, input: step.arguments ?? {} };

  switch (step.status) {
    case "running":
      return { ...base, state: "input-available" };
    case "ok":
      return { ...base, state: "output-available", output: step.result ?? null };
    case "error":
      return { ...base, state: "output-error", errorText: step.error ?? "The tool call failed." };
    case "denied":
      return { ...base, state: "output-error", errorText: step.error ?? "The call was denied." };
  }
}

function waitPart(interrupt: Interrupt, parts: Part[]): Part {
  if (interrupt.tool_call_id === undefined || interrupt.name === undefined) {
    return { type: "data-interrupt", id: interrupt.id, data: interrupt };
  }

  const id = toolCallId(interrupt.tool_call_id);
  const shown = parts.find((part) => part.type === "dynamic-tool" && part.toolCallId === id);
  const input = shown !== undefined && "input" in shown ? shown.input : (interrupt.arguments ?? {});

  return {
    type: "dynamic-tool",
    toolCallId: id,
    toolName: interrupt.name,
    input,
    state: "approval-requested",
    approval: { id: interrupt.id, requestReason: interrupt.message },
  };
}

function replaced(part: Part, waiting: Part[]): boolean {
  return part.type === "dynamic-tool" && waiting.some((wait) => wait.type === "dynamic-tool" && wait.toolCallId === part.toolCallId);
}
