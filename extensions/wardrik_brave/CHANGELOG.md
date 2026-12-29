# Changelog

## Unreleased

## 0.1.5 (2026-12-29)

- The documentation says what the package is for and how it relates to a web app, and the README lists what
  to read next.

## 0.1.4 (2026-12-29)

- The documentation starts with what the package does, without a notice about incomplete examples.

## 0.1.3 (2026-12-28)

- `WardrikBrave` implements `Wardrik.Search`. `{WardrikBrave, brave: MyApp.Brave}` works as before.
- A search with `freshness` sends Brave the dates of the period in place of its code.
- `WardrikBrave.Client.search/2` takes a `Wardrik.Search.Request`, and returns a list of results.
- Deprecated: `WardrikBrave.WebSearch`. Use `WardrikBrave.tools/2`, or `Wardrik.Search` with
  `WardrikBrave` as its backend. `wardrik_brave` 0.2.0 removes the module.

## 0.1.2 (2026-12-28)

- Tool descriptions and errors read more plainly.
- Web search without a key says that whoever runs the deployment gives it one in `brave.api_key`.

## 0.1.1 (2026-12-23)

- The message for a missing key says to ask whoever runs the deployment.

## 0.1.0 (2026-12-14)

- The first release that isn't a release candidate. A release with a breaking change will be 0.2.0.
- Requires `wardrik_core` 0.1.0.

## 0.1.0-rc.6 (2026-12-09)

- The docs show setup with Wardrik first.
- Requires `wardrik_core` 0.1.0-rc.18.

## 0.1.0-rc.5 (2026-11-16)

- **Upgrading:** `WardrikBrave.Client.summarized/1` is `summarize/1`.

## 0.1.0-rc.4 (2026-11-14)

- Requires `wardrik_core` 0.1.0-rc.8, whose modules tools and middleware are written with are
  named under `Wardrik`.

## 0.1.0-rc.3 (2026-11-11)

- `:key_help` says how to give web search a key, in your app's words. While there's no key, the
  tool's description and its error say it.

## 0.1.0-rc.2 (2026-11-02)

- Requires `wardrik_core` 0.1.0-rc.2.

## 0.1.0-rc.1 (2026-10-30)

- `web_search` through Brave's LLM Context API: the passages of each page that bear on the query,
  not a list of links.
- Freshness and exact date windows.
- `BRAVE_API_KEY` from the agent's `WardrikCore.Keys` first, then from the `:api_key` it was
  started with. An org can bring its own key.
- Keys held by a named process, never in an agent's saved state.
- Small results: 10 results and about 4,096 tokens, unless the agent asks for more.
- Offered by name in Wardrik, and by the daemon as `web_search`.
