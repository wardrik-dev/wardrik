# Working in this repository

These are the conventions for code, docs and pull requests in Wardrik. They apply to people and to
coding agents. Each package's `.credo.exs`, `credo/checks/` and `.reach.exs` enforce some of them.
The rest depend on review, so read this file before you change anything.

## Before you write code

- Write a short design check before you add a type or change one. List the types and the fields
  each one needs, count the places where code will branch on them, and describe at least one
  alternative with its count. Choose the design with fewer conditional paths and less coupling,
  even when it needs a refactor or more code.
- Ask a maintainer before you remove or narrow something users can do today, such as a config
  shape, a command, a route or support for several tenants. Ask before you reshape how a seam is
  wired, too. Describe the change and the alternatives, and wait for an answer. Small changes that
  keep behaviour the same can go ahead.
- Prefer a documented workaround to new code for an edge case. For example, `wardrik agent stop`
  only stops an agent, and the docs say to run `wardrik agent rm` to clear it out. Offer a code
  path only when no reasonable workaround exists, and say what it costs.
- Before you add a config key or an API field, check whether existing metadata or an existing seam
  can carry the value. Caller metadata, delivery headers and idempotency keys often can. A key
  for one use case widens a public surface forever.
- When a design needs a new guarantee, first check whether an existing seam can carry it, such as
  `Wardrik.Sink`, `Wardrik.Listener` or `:telemetry`. Keep exact guarantees only where the product
  reads them. Narrowing a capability is better than removing it.

## Design

### Operations first

Build each capability once, in core, as a named domain module. A surface translates its own input
into that module's request and renders the result. Surfaces are HTTP routes, CLI commands, MCP
tools, agent tools, channels and dashboard pages. A surface never re-implements the operation,
checks permissions on its own, or records the audit entry.

Before you write a new command, route or tool, find the core operation module it calls, and
write or extend that module first.

### One type per variant

Treat type checks as a smell inside the domain. These count as type checks:

- `nil` standing for a kind of thing
- `is_*` guards, or a `case` or `if` that picks behaviour by what a value is
- `function_exported?/3` and `Code.ensure_loaded?/1`
- matching on a struct's type to choose a path

Each one asks whether a separate type, a behaviour or a refactor removes the branch. Parsing text
or bytes at a boundary is where type checks belong.

- Model each independent question as its own behaviour, never as enum fields on one struct. If
  code has to switch on a `kind` or `target` field, the type is hiding combinations of state.
- A field whose `nil` changes behaviour is a discriminator too. When a new variant lacks fields
  that the existing type requires, make it a new struct. Don't make the fields optional. For
  example, webhook triggers are their own struct, not schedule triggers with `every: nil`.
- Don't make a struct field optional to avoid building the value earlier. Build the value where
  all its fields are known.
- Check each defensive line before you keep it, such as a guard, a fallback clause, a default for
  a value that is always given, or an `if Code.ensure_loaded?/1` around a required dependency.
  Ask what input reaches that line. If nothing does, remove the line. If a change needs many
  defensive branches, the design is wrong: change the types so the bad states can't occur,
  instead of adding a branch to every caller. Don't copy a guard from nearby code without
  checking that the reason still holds there.

### Function shape

- Put the subject first: the struct or value that the function acts on. Then put at most two
  positional arguments that identify the thing, then a keyword list for everything else.
  Required data never goes in the options.
- Who acted (`by:`) always goes in the options.
- When the same group of arguments travels through several calls, the group is a missing type.
  Make it a struct with `@enforce_keys` and a `t()`, named for what the group is. Build it once,
  where the group is first known.
- Don't let options change what a function returns. Write separate functions instead,
  such as `GenServer.cast/2` and `GenServer.call/3`.
- A data transformation takes and returns the same type. A side effect returns the thing that
  resulted from it, or `:ok` for a removal. Return Elixir values, never `%Task{}` or other
  wrappers. A caller that wants a task makes one.
- Match the libraries Elixir developers already know: `use X, otp_app: :my_app`, config in
  `runtime.exs`, behaviours with callbacks, one child spec. Name the library a new API should feel
  like, such as Ecto.Repo, Oban or Phoenix. If users would need to learn an internal concept to use
  it, treat that as a smell and say so.
- Before you open a pull request, list each public function that the change adds or changes, and
  check its signature against these rules.

### Dependencies and state

- Inject dependencies as values: supervisor child arguments, `init_info`, structs and function
  arguments. Don't add named lookups for values, because a node may run several instances.
- Use `:persistent_term` only for caches of data that can be rebuilt. Don't read application env
  at call time. Read it once at boot to build start options. Ask a maintainer before you add any
  other global state.
- Seams are behaviours. A host passes a seam as a `{module, opts}` tuple, checked with
  NimbleOptions' `:mod_arg`. The packages define no protocols, and a seam never takes the whole
  host.
- A setting that carries an endpoint, credentials or other trust is declared by name in
  `config.yaml`, and agent definitions refer to it only by that name. The list of names is the
  allowlist. For example, `mcp:`, `harnesses:` and `checkouts:` list names this way.
- A setting that extensions use needs three entry points: a `config.yaml` key, a start option, and
  a way to change it while the daemon runs. Document all three.
- Serialize only at the store's boundary. Each stored kind's `Wardrik.Store.Format` converts
  between the in-memory shape and JSON. In memory, keep atom keys, structs, keyword lists and
  tuples. Don't reshape domain data to suit storage.
- Put lifecycle logic in one place. For example, the one function that turns an agent ID into a
  process wakes sleeping agents. Callers don't change.

### Processes and failures

- Don't write `try`/`rescue` or a catch-all `catch` without a specific reason. Turns and tool calls
  run under a `Task.Supervisor`, so a crash there is logged, the turn is marked failed, and the
  agent takes its next message. Let contained code crash.
- Return expected failures as values, such as `{:error, reason}`, not as exceptions.
- A crash stops at the smallest supervisor that can recover from it. In every change that starts a
  process, check three things:
  1. The process is a named child, not started inside another process's `init/1`.
  2. You know what restarts when it crashes once, given the supervisor's strategy.
  3. You know what happens after 4 crashes in 5 seconds, when its supervisor gives up.

  Test the process by killing it once and then four times, and check that an agent's pid survives.
  Independent services are `:one_for_one` siblings. Use `:rest_for_one` only for real
  dependencies.
- A process that takes no options matches `[]` in `child_spec`, `start_link` and `init`, never
  `_opts`.
- Tools are copied into a new process for every tool call, so a tool's `run` must never capture a
  large term.

### What agents are sent

- Agents see a short index and load the detail when they need it. This is the pattern for tools,
  knowledge, connected sources and skills. For each feature, work out what it adds to every model
  call for an agent that never uses it, and keep that to one small tool or line.
- Text that people or models read never says "Wardrik". Write "the deployment" or "the daemon".
  The daemon's `name:` setting supplies the product name where one is needed. The
  `NoProductNameInText` check enforces this in `lib/`.

## Code style

- Write pipelines, not nested calls: `x |> a() |> b()`, not `b(a(x))`. Bind an intermediate value
  instead of passing a call as an argument. Interpolated atoms count as calls. Captures and specs
  are fine. Pipelines always span several lines, in tests too.
- Keep each function one `case` or `with` deep, even though Credo allows two. Move the inner
  branch into a private function.
- Don't fix a nested call by adding a clause that branches on the argument's type.
- Name functions with plain verbs for what they do, such as `read_kept` or `decode_source`. Never
  use nouns or past participles, such as `kept` or `polled`.
- Name modules and structs with plain nouns, never past participles or adjectives. For example,
  `Wardrik.Policy.Record`, not `Recorded`. Choose the plainest word, and reuse the word that the
  library, the daemon and the protocol already use for the concept.
- Write no `#` comments in code. The reason goes in `@doc`, `@moduledoc`, a changelog entry or a
  better name. The one exception is the reason a Credo or Reach check is disabled:
  `# credo:disable-for-next-line Wardrik.Credo.Check.X`, with the reason on the line above.
- Group all clauses of a function together. Fix every compiler warning in the change that meets
  it, even one that is already on `main`.
- Don't single out one integration, such as one search provider, in generic modules, docs or CLI
  messages. Describe the general mechanism, such as "a tool's key", and wire the integration where
  it is configured.
- In LiveView, use LiveView's own tools before custom JS hooks: `JS.ignore_attributes/1` for
  attributes that the client owns, stable ids with `:key` for lists, and streams for long lists.
- Commands that start, cancel, stop, remove, move or edit an agent belong under `wardrik agent`.
  `wardrik stop` stops the daemon.

## Docs

Read [docs/STYLE.md](docs/STYLE.md) before you write docs. In docs, READMEs, moduledocs, guides,
error messages, CLI output and prompts for models:

- Write explicit, plain, full sentences, even when they are longer: subject, verb, object, in that
  order. Say who does what. Name the thing again instead of writing "it" or "the one". Explicit is
  better than short.
- Cut whole sentences that a reader doesn't need. Never cut the words that a sentence needs to
  parse. Don't copy the compressed wording of older moduledocs.
- State limits as "You can't …", give the reason, then say how to succeed. Spell out conditions:
  "If the policy is invalid, the request returns `400` with a message that says what to fix."
  Turn chains of "otherwise" into a numbered list.
- Never write "Let's", "Notice", "Reach for", "we" or "To recap".
- Don't end a sentence with a comparison clause, such as ", as for X", ", as X does" or ", like X".
  State the fact on its own. If the comparison matters to the reader, give it its own sentence that
  names its subject. Introduce an example with "such as" or "for example".
- Use the module's own topic word. In `Wardrik.Notify`, an agent notifies; it doesn't tell.
- Explain the code in place. Don't compare Wardrik to other projects, don't name the formats it
  copies ("as in …"), and don't refer to plans, demos or past conversations. Don't name the hosting
  provider or runtime internals to justify a generic behaviour; describe the behaviour instead.
  Naming a system that the code works with, such as Postgres or Slack, is fine.
- Make guide examples end to end and real. Define every value where it is used, and check the guide
  with code that runs the same steps.
- Public docs assume published Hex packages, such as `{:wardrik, "~> 0.1"}`. Never document path
  dependencies.
- Elixir embedding belongs in HexDocs and package READMEs. The site in `docs/` covers the daemon,
  `config.yaml`, the HTTP API, the SDKs and concepts.
- Landing and overview pages use one short sentence per block. A table, transcript or example
  carries the detail.
- A package README links the first mention of each sibling package to its HexDocs page, and ends
  with a short `## Related` list.
- When you describe how well something scales, give numbers measured on a named machine and say
  how they were measured. Never claim figures that nobody measured.

## Changes and pull requests

- Cut each branch from `origin/main` in a worktree beside the checkout, such as
  `git worktree add ../wardrik-<branch> -b <branch> origin/main`. Never create worktrees inside the
  repository.
- Add a line for each user-facing change under `## Unreleased` in the CHANGELOG of each package
  that you change. If users must change their configuration, agent files, code or commands, start
  the line with `Breaking:` and add a step to `docs/src/content/docs/run/upgrade-and-back-up.md`.
  [VERSIONING.md](VERSIONING.md) holds the policy. After a rebase over a release pull request,
  check that your entries are still under `## Unreleased` and not under the released version.
- When you deprecate something, add a row to the table in [VERSIONING.md](VERSIONING.md#deprecated)
  with the version that removes it, which is the package's next `0.x.0`. Name that version in the
  `@deprecated` message too. The change that sets that version removes everything in the package's rows.
- Run the gate in each package that you change: `mix precommit`. Tests that fail inside it fail
  only when the VM exits, so the log can end with "passed successfully" after a failure. Write the
  log to a file, check the exit status, and search the log for `Result:` and `warning:`.
- When you add a field to a struct in `wardrik_core`, sibling packages may fail with a stale build.
  Run `mix compile --force` in them.
- If a test fails for a reason unrelated to your change, rerun CI to unblock the pull request. Also
  find the race and fix it in a small separate pull request. Run the test several times locally,
  for example with `mix test FILE --repeat-until-failure 20`.
- Take minor, safe dependency updates whenever `mix deps.get` makes them, in any pull request.
  When an update breaks something, fix the cause instead of pinning the old version. Check
  `mix hex.outdated --all` in the packages that you work in.
- Don't add build or CI machinery to cope with churn. Reduce churn instead: settle names and
  signatures before you build.
- Test each change live when it can be tested live, not only with fakes. Say in the pull request
  what was tested live and what wasn't.
- Sign every commit. Never pass `--no-gpg-sign` or `-c commit.gpgsign=false`. If signing fails,
  stop and ask.
- A commit message is one subject line with no body. A pull request description is one sentence.
  Leave out attribution lines, such as `Co-Authored-By` trailers or "Generated with" notes.
- Put related docs changes in one pull request.
- A rebase whose only conflicts are in Markdown files doesn't need the local gate before you push.
  CI runs it.
- Merge with `gh pr merge NUMBER -s --delete-branch`, only after `gh pr checks NUMBER` is green.
  A maintainer approves each release.
