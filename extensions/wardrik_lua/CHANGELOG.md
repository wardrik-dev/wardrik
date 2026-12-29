# Changelog

## Unreleased

## 0.1.3 (2026-12-29)

- The documentation says what the package is for and how it relates to a web app, and the README lists what
  to read next. The modules in the sidebar are grouped by what you use them for.

## 0.1.2 (2026-12-29)

- The documentation starts with what the package does, without a notice about incomplete examples.

## 0.1.1 (2026-12-28)

- Tool descriptions and errors read more plainly.
- A name that isn't a module name is refused with "words joined by dots, such as lib.csv".

## 0.1.0 (2026-12-14)

- The first release that isn't a release candidate. A release with a breaking change will be 0.2.0.
- Requires `wardrik_core` 0.1.0.

## 0.1.0-rc.6 (2026-12-10)

- A script calls the agent's tools as Lua functions. The agent's policy decides each call, as it
  decides the model's.
- `json.encode` and `json.decode` in scripts.
- With a `:library`, `run_lua` runs a script by `path` with `args`, and `require` loads modules
  from the library. `WardrikLua.Library` is the behaviour a library implements.
- Requires `wardrik_core` 0.1.0-rc.19.

## 0.1.0-rc.5 (2026-12-09)

- The docs show setup with Wardrik first.
- Requires `wardrik_core` 0.1.0-rc.18.

## 0.1.0-rc.4 (2026-12-02)

- A Lua error is reported in plain words.
- Requires `wardrik_core` 0.1.0-rc.15.

## 0.1.0-rc.3 (2026-11-14)

- Requires `wardrik_core` 0.1.0-rc.8, whose modules tools and middleware are written with are
  named under `Wardrik`.

## 0.1.0-rc.2 (2026-11-02)

- Requires `wardrik_core` 0.1.0-rc.2.

## 0.1.0-rc.1 (2026-10-30)

- `run_lua`, a tool that runs the Lua 5.3 an agent writes, in a sealed sandbox.
- The VM is `lua`, written in Elixir. It can't reach anything outside itself.
- `string`, `table`, `math`, `utf8` and the parts of `os` that touch nothing outside. `io`,
  `os.execute`, `require`, `load` and the like raise when called.
- Each run in a task of its own, under a deadline, a memory budget, a step budget and a call
  depth. `:limits` changes them.
- Offered by name in Wardrik, and by the daemon as `run_lua`.
