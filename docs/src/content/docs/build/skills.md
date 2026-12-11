---
title: Skills
description: "Give agents instructions for kinds of tasks as SKILL.md files, and Lua scripts they run to do the work exactly the same way each time."
sidebar:
  order: 5.5
---

A skill tells an agent how to approach one kind of task: which tools to use, in what order, and
what a good result looks like. A skill is a `SKILL.md` file in the agent's
[workspace](/concepts/files-and-memory/). The agent finds its skills with `search_files` and reads
the one a task needs.

A skill can include Lua scripts, which the agent runs with the `run_lua` tool. A script calls the
agent's tools as Lua functions, so work that would take the model many tool calls runs in one
step, the same way every time.

Skills use the [Agent Skills](https://agentskills.io) layout. A skill that contains only
instructions works without changes.

## Write a skill

```markdown title="skills/issue-triage/SKILL.md"
---
name: issue-triage
description: Triage a new GitHub issue, find duplicates and suggest labels.
---
Search open and closed issues for the error message before anything else.
Name a duplicate only when the steps to reproduce match. Suggest at most two labels.
```

- Put each skill in its own directory: `skills/<name>/SKILL.md`. Files a skill refers to go beside it.
- `description` says when to use the skill. The agent reads the description to choose a skill.
- A skill can't give an agent tools. The agent's `tools` and `policy` still decide what it can do.

## Add a script

Put scripts in the skill's `scripts/` directory. A script reads its inputs from the table `args`
and returns its result:

```lua title="skills/open-tasks/scripts/count.lua"
local found = tools.search_files{pattern = "^- \\[ \\]", glob = args.glob}
local counts = {}
for _, match in ipairs(found.matches) do
  counts[match.path] = (counts[match.path] or 0) + 1
end
return counts
```

Tell the agent in `SKILL.md` to run it:

```markdown title="skills/open-tasks/SKILL.md"
---
name: open-tasks
description: Count the open checklist items in a set of notes.
---
Run `skills/open-tasks/scripts/count.lua` with run_lua, with `glob` in `args`, such as
`projects/**`. Report the files with the most open items first.
```

The agent calls `run_lua` with the script's path and its arguments:

```json
{"path": "skills/open-tasks/scripts/count.lua", "args": {"glob": "projects/**"}}
```

The answer holds the value the script returned, such as `{"value": {"projects/site.md": 4}}`.

Code shared between scripts goes in a module. `require "skills.lib.dates"` loads
`skills/lib/dates.lua`, and the module's return value is what `require` returns. Each module loads
once per run.

## What a script can do

A script runs in a sandbox. It can use the agent's tools and files, and nothing else: it can't
reach the host's disk, network or environment.

- **Tools.** Each of the agent's other tools is a function in the table `tools`, taking one table
  of named arguments: `tools.read_file{path = "notes.md"}`. A call returns the tool's answer, or
  raises its error. `pcall` catches the error.
- **Policy.** The agent's policy decides each tool call a script makes, as it decides the model's
  calls. A call that needs approval fails inside the script. The model then makes that call on its
  own, so a person can approve it.
- **Outside content.** When a script reads [outside content](/concepts/outside-content/), the
  policy treats the script's later calls as it treats calls made after outside content in a turn.
  `run_lua`'s answer carries the `outside` label.
- **Files.** `path` and `require` read the agent's files and the workspaces shared with it, as
  `shared/<name>/...`. A script can't read files outside them.
- **Libraries.** `string`, `table`, `math`, `utf8`, `os.time`, `os.date`, `json.encode` and
  `json.decode` work. `io`, `load` and `os.execute` raise.

Each run has limits:

| Limit | Value |
| --- | --- |
| Time, tool calls included | 2 minutes |
| Tool calls | 50 |
| Memory | 64 MB |
| Steps the code executes | 10 million |
| Nested calls | 200 |

If a restart interrupts a `run_lua` call, Wardrik doesn't run the call again, because a script
can call tools that write. Instead, the call needs approval, like any other interrupted call that
isn't safe to repeat. See [Pull the plug](/examples/pull-the-plug/).

## Give an agent skills

Keep skills in a directory, such as one in git, and sync it into the agent's workspace:

```sh
wardrik agent files sync triage ./skills --to skills
```

Give the agent `files` and `run_lua`, and tell it to look for skills in its instructions:

```markdown title="~/.config/wardrik/agents/triage.md"
---
tools: [files, run_lua, github/*]
---
Before a task, run search_files for `^description:` in `skills/*/SKILL.md`. Read the skill that
fits the task, and follow it.
```

```sh
wardrik reload triage
```

`search_files` returns the `description` line of every skill in one call. The agent reads only the
skill it needs.

## Share skills between agents

Keep shared skills in one agent's workspace and mount it read-only in the others:

```yaml title="~/.config/wardrik/agents/triage.md"
tools: [files, run_lua]
workspace:
  shared:
    skills: {agent: agent:skills, mode: read}
```

```sh
wardrik agent files sync skills ./skills --delete
```

Tell each agent to search `shared/skills/*/SKILL.md` too. A shared script runs by its path in the
mount, such as `shared/skills/open-tasks/scripts/count.lua`, and loads shared modules as
`require "shared.skills.lib.dates"`. `config.yaml` sets who can mount the workspace. See
[Sharing workspaces](/concepts/files-and-memory/#sharing-workspaces).

## Let an agent write skills

An agent with `files` can write its own skills, scripts included. The agent can save work it does
often as a script, and run the script later by its path. To require approval for each skill the
agent writes, add this rule:

```yaml
policy:
  ask: ["write_file(skills/*)", "edit_file(skills/*)"]
```

A skill written in a turn that read [outside content](/concepts/outside-content/) is labeled
`outside`. Reading that skill labels the agent's turn `outside` too, and running a script from it
labels the run. This way, instructions from outside content can't come back later as a trusted
skill.
