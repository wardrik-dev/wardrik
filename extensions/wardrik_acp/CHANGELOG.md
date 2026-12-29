# Changelog

## Unreleased

## 0.1.3 (2026-12-29)

- The documentation says what the package is for and how it relates to a web app, and the README lists what
  to read next.

## 0.1.2 (2026-12-28)

- The package description and the `:harnesses` and `:checkouts` option docs read more plainly.

## 0.1.1 (2026-12-23)

- A task resumed after a restart says that the deployment restarted.

## 0.1.0 (2026-12-14)

- The first release that isn't a release candidate. A release with a breaking change will be 0.2.0.
- Requires `wardrik_core` 0.1.0.

## 0.1.0-rc.8 (2026-12-09)

- The docs show setup with Wardrik first.
- Requires `wardrik_core` 0.1.0-rc.18.

## 0.1.0-rc.7 (2026-12-02)

- A harness failure is reported in plain words.
- Requires `wardrik_core` 0.1.0-rc.15.

## 0.1.0-rc.6 (2026-11-16)

- `checkout` is optional, and the tool only offers it when there are checkouts. Work without one
  runs in a scratch directory of its own, `<worktrees>/<harness>/.scratch/...`, and returns its
  directory.
- `scratch`: how long a sweep keeps an unused scratch directory, a week by default.

## 0.1.0-rc.5 (2026-11-16)

- Stopping a connection waits for its harness to exit: `TERM`, then `KILL` after 3 seconds.

## 0.1.0-rc.4 (2026-11-16)

- Opening a connection no longer fails with `noproc` when one by the same name has just stopped.

## 0.1.0-rc.3 (2026-11-14)

- Requires `wardrik_core` 0.1.0-rc.8, whose modules tools and middleware are written with are
  named under `Wardrik`.

## 0.1.0-rc.2 (2026-11-11)

- README: run a coding agent without asking, by policy or by its own mode.

## 0.1.0-rc.1 (2026-11-06)

- `WardrikACP`, which runs coding agents over ACP, and gives an agent each one as a WardrikCore
  capability.
- `WardrikACP.Harness`, a coding agent as data: command, environment, session `_meta`, config
  options, instructions and context files.
- Each piece of work has its own git worktree, branch and session.
- Each permission request runs through the agent's middleware as a tool call named by its ACP
  kind. It can be allowed, refused or parked.
- A parked request is answered when the call resumes, after the coding agent stopped too.
- Session cost in USD, measured per call.
- Each request has an ID of its own, `<call ID>:<toolCallId>`. The answer to the call goes to it.
- `WardrikACP.Checkout`: a checkout's `base`, where new branches start, and `fetch`.
- `WardrikACP.sweep/1` removes worktrees whose work is in the base, stopping their idle coding
  agents. It runs at start and every `sweep` milliseconds.
- Guide: Get started, Claude Code end to end in IEx.
