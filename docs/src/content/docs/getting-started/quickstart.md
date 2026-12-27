---
title: Quickstart
description: "Run an agent, review its proposed file write, and approve the call."
---

Create an agent that saves a note. Review the proposed file write before allowing it to run.

## 1. Install and configure Wardrik

```sh
curl -fsSL https://wardrik.tech/install.sh | sh
```

The install script then runs `wardrik init`. Choose a model provider, enter your API key, and
choose how much agents do without asking you. `init` creates the configuration, starts the daemon,
and offers to open the chat in your browser.

On macOS, you can install Wardrik with Homebrew instead, then run `wardrik init` yourself:

```sh
brew install wardrik-dev/tap/wardrik
wardrik init
```

For Docker or non-interactive setup, see [Install](/getting-started/install/).

## 2. Create an agent

Save this file as `~/.config/wardrik/agents/notes.md`:

```markdown title="~/.config/wardrik/agents/notes.md"
---
description: Saves notes for the team.
tools: [files]
policy:
  ask:
    write_file: Review the note before saving it.
---
Save notes when asked. Use the requested filename and text.
```

The filename sets the agent’s name: `notes`. The YAML configures its tools and permissions;
the Markdown body provides its instructions. It uses the model selected during setup.

## 3. Request a note

```sh
wardrik reload
wardrik ask notes "Write HELLO.md with the text: Hello from Wardrik."
```

Wardrik shows the proposed `write_file` call and prompts for approval. Review the filename and
text, then type `y` to save the note. Press Enter to leave the call pending.

To approve later, list pending calls and copy the call ID:

```sh
wardrik approval ls
wardrik approval approve notes CALL_ID
```

To reject a pending call instead:

```sh
wardrik approval deny notes CALL_ID --reason "Use a different filename."
```

The agent receives the reason and can propose a revised call.

## 4. Read the saved note

```sh
wardrik ask notes "Read HELLO.md and show its contents."
```

The reply includes `Hello from Wardrik.` The file is saved in the agent’s persistent workspace,
which is separate from your local filesystem.

## Next steps

- [Connect your app](/getting-started/connect-your-app/) from TypeScript, Python, Ruby or any language.
- [Add your first tool](/build/first-tool/) in TypeScript, Python or Ruby to call your application code.
- [Connect MCP servers](/build/mcp/) to use existing integrations.
- [Use the assistant](/build/assistant/) to create agents through requests and approvals.
- [Browse examples](/examples/) for support, incident response, and personal automation.
