# Changelog

## Unreleased

## 0.1.4 (2026-12-29)

- The documentation says what the package is for and how it relates to a web app, and the README lists what
  to read next. The modules in the sidebar are grouped by what you use them for.

## 0.1.3 (2026-12-28)

- A type that refers to itself is described as "The X type described above." Tool descriptions
  and errors read more plainly.

## 0.1.2 (2026-12-17)

- A key's source can name the keys it comes from, as `{:key, name, {module, opts}}`, so an API reads
  the keys of whoever saved it, whoever the agent works for.

## 0.1.1 (2026-12-17)

- An API's tools are a group, with a summary from the API's description. An agent with
  `Wardrik.ToolGroups` opens the ones it needs, so you can offer a whole API.
- A tool no longer holds its API's whole description. Each call copied it once for every tool the agent
  had, which took gigabytes of memory for a large API.
- `WardrikRest.Spec` has `:summary`.

## 0.1.0 (2026-12-14)

- The first release that isn't a release candidate. A release with a breaking change will be 0.2.0.
- Requires `wardrik_core` 0.1.0.

## 0.1.0-rc.8 (2026-12-11)

- An API's `max_result_bytes` is now the tool runner's cap, as the `:max_result_bytes`
  annotation on each of its tools. A long answer keeps its start and end, not only its start.
- Requires `wardrik_core` 0.1.0-rc.20.

## 0.1.0-rc.7 (2026-12-09)

- The docs show setup with Wardrik first.
- Requires `wardrik_core` 0.1.0-rc.18.

## 0.1.0-rc.6 (2026-12-03)

- An operation whose tool name has more than 64 characters is now offered. Before, a glob in
  `only` left it out, and naming it in `only` was an error. The model sees a shortened name.
- Requires `wardrik_core` 0.1.0-rc.16.

## 0.1.0-rc.5 (2026-12-02)

- A failed call is reported in plain words, and an error body that isn't text is shown as JSON.
- Requires `wardrik_core` 0.1.0-rc.15.

## 0.1.0-rc.4 (2026-11-17)

- A credential that gives a URL to connect to is refused, with why: only MCP servers take one.
- Requires `wardrik_core` 0.1.0-rc.13.

## 0.1.0-rc.3 (2026-11-16)

- A refused token is reported with `Wardrik.Credentials.report_refusal/2`.
- Requires `wardrik_core` 0.1.0-rc.12.

## 0.1.0-rc.2 (2026-11-14)

- Requires `wardrik_core` 0.1.0-rc.8, whose modules tools and middleware are written with are
  named under `Wardrik`.

## 0.1.0-rc.1 (2026-11-13)

- One tool per operation of an HTTP API, from its description.
- Reads OpenAPI 3.0 and 3.1, in JSON or YAML, as `{WardrikRest.OpenAPI, url: url}`, `path:` or
  `document:`, with JSON and form-encoded bodies. Reads Google Discovery documents as
  `{WardrikRest.Discovery, url: url}` or `document:`. Other formats are a module with the
  `WardrikRest.Reader` behaviour.
- Credentials from `WardrikCore.Credentials` (a person's sign-in) or `WardrikCore.Keys`, sent only
  to the configured base URL. A refused token is refreshed once; a missing sign-in waits for it.
- `only`, `read_only` and `idempotent` by name or glob. A glob leaves out operations whose tool
  names would be over 64 characters.
- `schemes`: schemes a description doesn't name, sent on every operation before its own.
- Answers over `max_result_bytes` (128 KB unless set) are cut, with a note to ask for less.
- `WardrikRest.API.schema/0`, to check options before loading.
- A tool's schema is fitted into `max_schema_bytes` (16 KB unless set): types deeper than fit are
  named instead, by type or by their path from the tool, and `<api>__describe` gives their
  fields. Where even that is too long, arguments keep their descriptions' first sentence. Specs keep their schemas as named
  `types`; Google's long type names are shortened, and its `UNSPECIFIED` and `UNKNOWN` enum
  values left out.
- `argument_headers`: headers each tool takes as optional arguments, such as Google Ads'
  `login-customer-id`.
