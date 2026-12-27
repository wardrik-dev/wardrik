import type { TimelineStream } from "./events.ts";
import type { Http } from "./http.ts";
import { AgentOperations } from "./operations.ts";
import type { Ask, Interrupt, Timeline, WardrikEvent } from "./protocol.ts";
import { type CallOptions, Runner, type StreamOptions } from "./runner.ts";

/** The items that `timeline`, `streamTimeline` and `eachTimelinePage` read in one page when `limit` is left out. */
const timelineLimit = 20;

/** What `timeline` takes. */
export type TimelineInput = Parameters<AgentOperations["timeline"]>[0];

/** What `eachTimelinePage` takes. */
export interface TimelinePageInput {
  /** The most items in each page. Defaults to 20. */
  limit?: number | undefined;
  /** Start from the page before the item with this ID, instead of from the newest page. */
  before?: string | undefined;
}

/** Options for `stream` and `reply`. */
export interface StreamAskOptions {
  /** The message's ID. A retry with the same ID is queued once. Defaults to a random UUID. */
  id?: string | undefined;
  signal?: AbortSignal | undefined;
}

/** What `reply` resolves to: the run's text, the interrupts the run waits for, or how the run ended. */
export type Reply =
  | { status: "completed"; message: string; run: string; text: string }
  | { status: "waiting"; message: string; run: string; interrupts: Interrupt[] }
  | { status: "failed" | "cancelled"; message: string; run: string; error: string | undefined };

const ends = new Set(["wardrik.run.completed", "wardrik.run.failed", "wardrik.run.cancelled"]);

/** @internal The run an event belongs to: the trace id of its `traceparent`. */
export const runOf = (event: WardrikEvent): string | undefined => event.traceparent.split("-")[1];

const asked = (input: string | Ask, id: string): Ask => (typeof input === "string" ? { id, content: input } : { ...input, id });

/** Options for `wardrik.agent`. */
export interface AgentOptions {
  /** A conversation's ID. Each conversation has its own history. Defaults to the agent's main conversation. */
  conversation?: string | undefined;
}

/**
 * An agent, or one of its conversations. Returned by `wardrik.agent`.
 *
 * - Most methods make one request, to the `agent.*` operation of the same name.
 * - `stream` and `reply` also follow the run that answers a message.
 * - Methods that can act on a conversation act on `conversation`.
 * - `timeline`, `streamTimeline` and `eachTimelinePage` read a conversation one page at a time.
 */
export class Agent extends AgentOperations {
  readonly #runner: Runner;

  /** @internal */
  constructor(http: Http, agent: string, options: AgentOptions = {}) {
    const runner = new Runner(http);
    super(runner, agent, options.conversation);
    this.#runner = runner;
  }

  /**
   * Reads one page of the conversation: the newest 20 items, oldest first. `limit` sets how many
   * items the page holds. `more` is `true` when the conversation has older items. To read the page
   * before, pass the ID of the page's first item as `before`.
   *
   * ```ts
   * const page = await agent.timeline();
   * const older = page.more ? await agent.timeline({ before: page.items[0]!.id }) : undefined;
   * ```
   *
   * To read every page, use `eachTimelinePage`.
   */
  override timeline(input: TimelineInput = {}, options: CallOptions = {}): Promise<Timeline> {
    return super.timeline({ ...input, limit: input.limit ?? timelineLimit }, options);
  }

  /**
   * Like `timeline`, then follows each change as it happens: the newest page first, with 20 items
   * unless `limit` sets how many, then the items each change touches. See `TimelineStream`.
   */
  override streamTimeline(
    input: Parameters<AgentOperations["streamTimeline"]>[0] = {},
    options: StreamOptions = {},
  ): TimelineStream {
    return super.streamTimeline({ ...input, limit: input.limit ?? timelineLimit }, options);
  }

  /**
   * Yields each page of the conversation, newest page first, until the oldest. Each page holds 20
   * items, oldest first, unless `limit` sets how many. It reads the next page only when the loop
   * asks for it, so a loop that stops early reads no more pages.
   *
   * ```ts
   * const pages: Timeline[] = [];
   * for await (const page of agent.eachTimelinePage({ limit: 100 })) pages.unshift(page);
   * const items = pages.flatMap((page) => page.items);
   * ```
   */
  async *eachTimelinePage(input: TimelinePageInput = {}, options: CallOptions = {}): AsyncGenerator<Timeline> {
    let page = await this.timeline(input, options);
    yield page;

    while (page.more) {
      page = await this.timeline({ limit: input.limit, before: page.items[0]!.id }, options);
      yield page;
    }
  }

  /**
   * Sends a message and yields the events of the run that answers it, until the run ends.
   *
   * ```ts
   * for await (const event of agent.stream("What's on fire?")) {
   *   if (event.type === "wardrik.message.delta") process.stdout.write(event.data.delta);
   *   if (event.type === "wardrik.run.interrupted") {
   *     for (const interrupt of event.data.interrupts) await agent.approve(interrupt.id);
   *   }
   * }
   * ```
   *
   * When each interrupt is approved or denied, the interrupted run continues on the same stream.
   */
  async *stream(input: string | Ask, options: StreamAskOptions = {}): AsyncGenerator<WardrikEvent> {
    const id = options.id ?? (typeof input === "string" ? undefined : input.id) ?? crypto.randomUUID();
    const { cursor } = await this.ask(asked(input, id), { signal: options.signal });
    let run: string | undefined;

    const from = { agent: this.agent, conversation: this.conversation, after: cursor };

    for await (const event of this.#runner.stream("agent.events", from, options)) {
      if (event.type === "wardrik.message.created" && event.data.message.id === id) {
        yield event;
      } else if (event.type === "wardrik.run.started" && event.data.run.message_ids?.includes(id)) {
        run = event.data.run.id;
        yield event;
      } else if (run !== undefined && (runOf(event) === run || event.type === "wardrik.agent.started")) {
        yield event;
        if (ends.has(event.type)) return;
      }
    }
  }

  /**
   * Sends a message, and resolves when the run that answers it ends or waits for a person.
   *
   * ```ts
   * const reply = await agent.reply("What's on fire?");
   * if (reply.status === "completed") console.log(reply.text);
   * ```
   */
  async reply(input: string | Ask, options: StreamAskOptions = {}): Promise<Reply> {
    const id = options.id ?? (typeof input === "string" ? undefined : input.id) ?? crypto.randomUUID();
    let text = "";

    for await (const event of this.stream(input, { ...options, id })) {
      const run = runOf(event) ?? "";

      switch (event.type) {
        case "wardrik.message.completed":
          text = event.data.message.parts.flatMap((part) => (part.type === "text" ? [part.content ?? ""] : [])).join("");
          break;
        case "wardrik.run.interrupted":
          return { status: "waiting", message: id, run, interrupts: event.data.interrupts };
        case "wardrik.run.completed":
          return { status: "completed", message: id, run, text };
        case "wardrik.run.failed":
          return { status: "failed", message: id, run, error: event.data.error?.message };
        case "wardrik.run.cancelled":
          return { status: "cancelled", message: id, run, error: undefined };
      }
    }

    throw new Error("The stream ended before the run did.");
  }
}
