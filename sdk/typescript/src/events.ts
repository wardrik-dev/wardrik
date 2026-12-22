import { setTimeout as sleep } from "node:timers/promises";
import { WardrikError } from "./errors.ts";
import type { Http } from "./http.ts";
import type { EventOf, EventType, Timeline, WardrikEvent, WorkflowRun } from "./protocol.ts";
import { messages } from "./sse.ts";

/** Where a stream reads from. */
export interface StreamFrom {
  /** The query each request carries, besides the cursor. */
  query?: Record<string, unknown>;
  /** The cursor to read after. Defaults to the next event written. */
  after?: string | undefined;
  signal?: AbortSignal | undefined;
}

/** Handlers for `wardrik.listen`, by event type. Each handler receives the event and the cursor after it. */
export type Handlers = {
  [T in EventType]?: (event: EventOf<T>, cursor: string) => unknown;
};

/** Options for `wardrik.listen`. */
export interface ListenOptions {
  /** Agent IDs to follow, with their conversations. */
  agents: string[];
  /** The cursor to resume after. Defaults to the next event written. */
  after?: string | undefined;
  signal?: AbortSignal | undefined;
}

const firstDelay = 250;
const lastDelay = 10_000;

/**
 * Events after a cursor, as an async iterable. Returned by the `stream*` methods.
 *
 * Integration fragment: obtain `agent` from a connected client, load `saved`, and implement `save`.
 *
 * ```ts
 * const events = agent.streamEvents({ after: saved });
 * for await (const event of events) await save(event, events.cursor);
 * ```
 *
 * - Reconnects after any drop and resumes after `cursor`.
 * - Throws a `WardrikError` for a status below 500.
 * - Deltas and tool progress don't move the cursor, and aren't resent after a reconnect.
 * - `wardrik.events.dropped` means that events after the cursor were trimmed from the log.
 * - Never ends by itself. Stop it with `signal`.
 */
export class EventStream implements AsyncIterable<WardrikEvent> {
  /** Resolves when the stream first opens. Rejects if it can't open. */
  readonly opened: Promise<void>;

  readonly #http: Http;
  readonly #path: string;
  readonly #query: Record<string, unknown>;
  readonly #head: () => Promise<string>;
  readonly #signal: AbortSignal | undefined;
  #after: string | undefined;
  #open!: () => void;
  #fail!: (error: unknown) => void;

  /** @internal */
  constructor(
    http: Http,
    path: string,
    from: StreamFrom,
    head: () => Promise<string>,
  ) {
    this.#http = http;
    this.#path = path;
    this.#query = from.query ?? {};
    this.#head = head;
    this.#signal = from.signal;
    this.#after = from.after;

    this.opened = new Promise((resolve, reject) => {
      this.#open = resolve;
      this.#fail = reject;
    });
    this.opened.catch(() => {});
  }

  /** The cursor to resume after. Save it and pass it back as `after`. */
  get cursor(): string | undefined {
    return this.#after;
  }

  async *[Symbol.asyncIterator](): AsyncGenerator<WardrikEvent> {
    const stop = new AbortController();
    const signal = this.#signal
      ? AbortSignal.any([this.#signal, stop.signal])
      : stop.signal;

    try {
      yield* this.#stream(signal);
    } catch (error) {
      this.#fail(error);
      throw error;
    } finally {
      stop.abort();
    }
  }

  async *#stream(signal: AbortSignal): AsyncGenerator<WardrikEvent> {
    let delay = firstDelay;
    this.#after ??= await this.#head();

    while (!signal.aborted) {
      let response: Response;

      try {
        response = await this.#http.send("GET", this.#path, {
          headers: {
            accept: "text/event-stream",
            ...(this.#after === undefined
              ? {}
              : { "last-event-id": this.#after }),
          },
          query: this.#query,
          signal,
        });
      } catch (error) {
        if (signal.aborted) return;
        if (error instanceof WardrikError && error.status < 500) throw error;
        await sleep(delay, undefined, { signal }).catch(() => {});
        delay = Math.min(delay * 2, lastDelay);
        continue;
      }

      this.#open();
      delay = firstDelay;

      try {
        for await (const message of messages(response.body!)) {
          const event = JSON.parse(message.data) as WardrikEvent;
          if (message.id !== undefined) this.#after = message.id;
          yield event;
        }
      } catch (error) {
        if (signal.aborted) return;
        if (error instanceof SyntaxError) throw error;
      }

      await sleep(delay, undefined, { signal }).catch(() => {});
    }
  }
}

/** An item of a timeline: a message someone sent, or a run that answered. */
export type TimelineItem = Timeline["items"][number];

/**
 * One element of `streamTimeline`. The first is the newest page, with `more`. Each after it is one
 * change: the items an event touched, whole; `cleared` where the conversation was cleared and the
 * items before it are gone; or a `delta` of text a model streams, which the run holds whole once
 * the step ends.
 */
export type TimelineChange =
  | { items: TimelineItem[]; more: boolean }
  | { items: TimelineItem[] }
  | { items: []; cleared: true }
  | { delta: { message: string; text: string } };

/**
 * Values that change, as an async iterable: each value as the server sends it.
 *
 * - Reconnects after any drop. Each connection starts again with the value as it is.
 * - Throws a `WardrikError` for a status below 500.
 * - Never ends by itself. Stop it with `signal`.
 */
export class ChangeStream<T> implements AsyncIterable<T> {
  /** Resolves when the stream first opens. Rejects if it can't open. */
  readonly opened: Promise<void>;

  readonly #http: Http;
  readonly #path: string;
  readonly #query: Record<string, unknown>;
  readonly #signal: AbortSignal | undefined;
  #open!: () => void;
  #fail!: (error: unknown) => void;

  /** @internal */
  constructor(http: Http, path: string, from: Omit<StreamFrom, "after">) {
    this.#http = http;
    this.#path = path;
    this.#query = from.query ?? {};
    this.#signal = from.signal;

    this.opened = new Promise((resolve, reject) => {
      this.#open = resolve;
      this.#fail = reject;
    });
    this.opened.catch(() => {});
  }

  async *[Symbol.asyncIterator](): AsyncGenerator<T> {
    const stop = new AbortController();
    const signal = this.#signal
      ? AbortSignal.any([this.#signal, stop.signal])
      : stop.signal;

    try {
      yield* this.#stream(signal);
    } catch (error) {
      this.#fail(error);
      throw error;
    } finally {
      stop.abort();
    }
  }

  async *#stream(signal: AbortSignal): AsyncGenerator<T> {
    let delay = firstDelay;

    while (!signal.aborted) {
      let response: Response;

      try {
        response = await this.#http.send("GET", this.#path, {
          headers: { accept: "text/event-stream" },
          query: this.#query,
          signal,
        });
      } catch (error) {
        if (signal.aborted) return;
        if (error instanceof WardrikError && error.status < 500) throw error;
        await sleep(delay, undefined, { signal }).catch(() => {});
        delay = Math.min(delay * 2, lastDelay);
        continue;
      }

      this.#open();
      delay = firstDelay;

      try {
        for await (const message of messages(response.body!))
          yield JSON.parse(message.data) as T;
      } catch (error) {
        if (signal.aborted) return;
        if (error instanceof SyntaxError) throw error;
      }

      await sleep(delay, undefined, { signal }).catch(() => {});
    }
  }
}

/**
 * A conversation's timeline as it changes, as an async iterable. Returned by `streamTimeline`.
 *
 * Integration fragment: obtain `agent` from a connected client, and implement `show`.
 *
 * ```ts
 * for await (const change of agent.streamTimeline({ limit: 30 })) show(change);
 * ```
 *
 * - Reconnects after any drop. Each connection starts again with the newest page.
 * - Throws a `WardrikError` for a status below 500.
 * - Never ends by itself. Stop it with `signal`.
 */
export class TimelineStream extends ChangeStream<TimelineChange> {}

/**
 * A workflow run as it changes, as an async iterable. Returned by `streamGet` of
 * `workflowRuns`.
 *
 * Integration fragment: implement `show`.
 *
 * ```ts
 * const wardrik = new Wardrik();
 * for await (const run of wardrik.workflowRuns.streamGet("acme", "wfr_01")) show(run);
 * ```
 *
 * - Each connection starts with the run as it is, then sends the run again each time it changes.
 * - Reconnects after any drop.
 * - Throws a `WardrikError` for a status below 500.
 * - Never ends by itself, because running a run's failed jobs again changes the same run. Stop it
 *   with `signal`.
 */
export class WorkflowRunStream extends ChangeStream<WorkflowRun> {}
