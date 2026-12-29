# Writing the docs

Help developers understand Wardrik, run it, and build with it.

Wardrik is the open-source server for running agents. People install it once, and connect from any app,
in any language. Say so in these words wherever a page, a README or a package introduces Wardrik. Rules,
approvals and recovery are the reasons to choose Wardrik, not what Wardrik is. Wardrik Cloud is managed
Wardrik.

- Lead with what the reader can accomplish, then explain how.
- Use familiar technical terms and natural sentences. Keep the context needed to understand them.
- Show runnable examples with prerequisites and expected results. Label illustrative output.
- When an example is partial, say in a plain sentence which file it goes in or what the reader's app
  defines. Don't call it a "fragment", and don't open a page with a note about setup.
- Say in each module's opening what the module belongs to, and explain or link each concept that the
  page uses, such as a workflow's step. From any module, a reader reaches the guide that introduces
  its concepts in one or two links.
- Start each section of a guide with every variable that the section uses, such as `scope`. Refer to an
  agent by its ID.
- Explain concepts when readers first need them. Use consistent names for the same thing.
- Remove repetition. Link to reference pages for complete settings, fields, and edge cases.
- State guarantees and limitations precisely, especially for approvals, budgets, security, and recovery.
- Choose paragraphs, lists, and tables to suit the information. Optimize for understanding, not a word count.
- Keep installation commands, release versions, and examples consistent.
- Don't end a sentence with a comparison clause, such as ", as for X", ", as X does" or ", like X". State the fact on its own. If the comparison matters to the reader, give it its own sentence that names its subject. Introduce an example with "such as" or "for example".

The site covers the daemon, CLI, configuration, agent files, HTTP API, and SDKs.
Show each SDK example in TypeScript, Python and Ruby, in `<Tabs syncKey="language">` in that order. A page about the HTTP API or
about connecting an app can add curl. When an SDK lacks something that the page describes, say so and show what to do instead. Don't assume that readers know Elixir, and don't link to
HexDocs: explain what they need on the page. Document Elixir embedding in HexDocs and package READMEs.

Give each Elixir package the same path from simple to advanced:

- The README says in one bold sentence what the package lets the reader do, and explains it in plain words.
  Then it installs the package, shows the smallest use, and adds one idea in each section. A `## Guides`
  table before `## Related` lists what to read for each task.
- A module that people use directly opens with what it's for and when to use it. Compare it to something
  that a web app developer already knows, when a close match exists.
- `groups_for_modules` starts with "Start here". Modules that most apps never call go in the last group.

For Elixir packages, use `MyApp.AgentRuntime` in examples, generate option documentation from
NimbleOptions schemas, and verify guides in a fresh IEx session.
