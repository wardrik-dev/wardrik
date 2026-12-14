import { createUIMessageStream, createUIMessageStreamResponse } from "ai";
import type { UIMessage, UIMessageChunk } from "ai";
import { runOf, type Agent } from "./agent.ts";
import type { Interrupt, Timeline, Tool, WardrikEvent } from "./protocol.ts";

/** The data parts an agent's messages can carry. */
export type WardrikDataParts = {
  /** Questions the person might ask next, as `wardrik.prompts.suggested` gives them. */
  prompts: { prompts: string[] };
  /** A call the run waits on that isn't a tool approval, such as an account to connect. */
  interrupt: Interrupt;
};

/** A message in an agent's conversation, for `useChat<WardrikUIMessage>()`. */
export type WardrikUIMessage = UIMessage<unknown, WardrikDataParts>;

type Chunk = UIMessageChunk<unknown, WardrikDataParts>;
type Part = WardrikUIMessage["parts"][number];
type TimelineRun = Extract<Timeline["items"][number], { kind: "run" }>;
type TimelineStep = TimelineRun["steps"][number];

/** Options for `toUIMessageStream` and `toUIMessageStreamResponse`. */
export interface ChatStreamOptions {
  /** Stops following the run, for example the request's `signal`. */
  signal?: AbortSignal | undefined;
  /**
   * Turns an error into the text the browser sees. The AI SDK's default hides the error's
   * message.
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
 * Answers `useChat`'s request for `agent`, as an AI SDK UI message stream.
 *
 * - When the last message is the person's, it is sent to the agent, and the stream follows the
 *   run that answers it.
 * - When the last message is the agent's and has tool approvals the person answered, each call
 *   is approved or denied, and the stream follows the run as it continues. An approval's `reason`
 *   is sent as its note, and a denial's as its reason. The model reads both.
 *
 * The agent keeps the conversation's history, so only the last message is read. The stream ends
 * when the run ends or waits for a person. A tool approval is sent as a `tool-approval-request`,
 * and any other wait as a `data-interrupt` part. A call a person denied ends `output-denied`, and
 * one the policy refused ends `output-error` with the policy's reason. A failed run, or a failed
 * request to Wardrik, is sent as an `error` chunk whose text `onError` gives.
 *
 * ```ts
 * export async function POST(request: Request) {
 *   const { id, messages } = await request.json();
 *   const agent = wardrik.agent("agt_support", { conversation: id });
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

/** Like `toUIMessageStream`, as the `Response` a route handler returns. */
export function toUIMessageStreamResponse(
  agent: Agent,
  messages: WardrikUIMessage[],
  options: ChatStreamOptions = {},
): Response {
  const stream = toUIMessageStream(agent, messages, options);
  return createUIMessageStreamResponse({ stream });
}

/**
 * Reads `agent`'s conversation as `useChat`'s initial messages.
 *
 * A run waiting on a tool approval has that tool part in the `approval-requested` state, so the
 * person can answer it after a reload.
 *
 * ```ts
 * const messages = await loadUIMessages(wardrik.agent("agt_support", { conversation: id }));
 * ```
 */
export async function loadUIMessages(agent: Agent, options: { signal?: AbortSignal | undefined } = {}): Promise<WardrikUIMessage[]> {
  const timeline = await agent.timeline({ signal: options.signal });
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
        return this.#output(event);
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

  #deny(call: string, reason: string, by: string): void {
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
