import { WardrikError } from "./errors.ts";

export interface Request {
  body?: unknown;
  headers?: Record<string, string>;
  query?: Record<string, unknown>;
  signal?: AbortSignal | undefined;
  /** Statuses of 400 and above to return instead of throwing. */
  accept?: number[];
}

/** Who a request is from: a bearer token, and for an app's token, the person it acts for. */
export interface Credentials {
  token: string;
  user?: string | undefined;
}

/** The longest `Retry-After`, in seconds, that a request waits before it's sent again. */
const longestRetryAfter = 60;

/** Returns the seconds a `503` says to wait before sending the request again, or `undefined`. */
const retryAfter = (response: Response): number | undefined => {
  const header = response.headers.get("retry-after");
  if (response.status !== 503 || header === null || header.trim() === "") return undefined;
  const seconds = Number(header);
  return Number.isInteger(seconds) && seconds >= 0 && seconds <= longestRetryAfter ? seconds : undefined;
};

const wait = (seconds: number, signal: AbortSignal | undefined): Promise<void> =>
  new Promise((resolve, reject) => {
    const abort = () => {
      clearTimeout(timer);
      reject(signal!.reason);
    };
    const timer = setTimeout(() => {
      signal?.removeEventListener("abort", abort);
      resolve();
    }, seconds * 1000);
    signal?.addEventListener("abort", abort, { once: true });
  });

/** Makes requests to one server with one bearer credential. */
export class Http {
  readonly url: string;
  readonly token: string;
  readonly #user: string | undefined;
  readonly #fetch: typeof fetch;
  readonly #maxRetries: number;

  constructor(url: string, credentials: Credentials, fetcher: typeof fetch, maxRetries = 2) {
    this.url = url.replace(/\/+$/, "");
    this.token = credentials.token;
    this.#user = credentials.user;
    this.#fetch = fetcher;
    this.#maxRetries = maxRetries;
  }

  /**
   * Sends `method` to `path`. Throws a `WardrikError` for a status of 400 or above. A `503` with a
   * `Retry-After` of at most a minute is sent again after that many seconds, up to `maxRetries`
   * times.
   */
  async send(method: string, path: string, request: Request = {}): Promise<Response> {
    const headers: Record<string, string> = {
      authorization: `Bearer ${this.token}`,
      ...(this.#user === undefined ? {} : { "wardrik-user": this.#user }),
      ...request.headers,
    };

    let body: string | undefined;
    if (request.body !== undefined) {
      headers["content-type"] = "application/json";
      body = JSON.stringify(request.body);
    }

    const init = {
      method,
      headers,
      ...(body === undefined ? {} : { body }),
      ...(request.signal === undefined ? {} : { signal: request.signal }),
    };

    let response = await this.#fetch(this.#address(path, request.query), init);
    for (let retries = this.#maxRetries; retries > 0; retries--) {
      const seconds = retryAfter(response);
      if (seconds === undefined) break;
      await response.body?.cancel();
      await wait(seconds, request.signal);
      response = await this.#fetch(this.#address(path, request.query), init);
    }

    if (response.status >= 400 && !request.accept?.includes(response.status)) {
      throw await WardrikError.from(response);
    }

    return response;
  }

  /** Sends `method` to `path` and returns the JSON body, or `undefined` if it's empty. */
  async json<T>(method: string, path: string, request: Request = {}): Promise<T> {
    const response = await this.send(method, path, request);
    const text = await response.text();
    return (text === "" ? undefined : JSON.parse(text)) as T;
  }

  #address(path: string, query: Request["query"]): string {
    const params = new URLSearchParams();
    for (const [key, value] of Object.entries(query ?? {})) {
      for (const one of [value ?? []].flat()) params.append(key, String(one));
    }

    const search = params.size > 0 ? `?${params}` : "";
    return this.url + path + search;
  }
}
