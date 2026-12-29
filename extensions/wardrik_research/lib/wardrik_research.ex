defmodule WardrikResearch do
  @moduledoc """
  Lets agents research a question in depth. An agent gets the tool `deep_research`, which looks at
  the question from several angles at once, and then combines what it finds into one answer.

  Use it for questions that one search can't answer, such as "How do our competitors price this?"
  Each angle has a researcher: another agent with the same tools, which works only on its part.
  The agent needs a search tool, such as the one in `wardrik_brave`, for the researchers to find
  sources with.

  Add both to your runtime as capabilities. A capability is a named set of tools that an agent's
  definition can ask for: see [Define agents](https://hexdocs.pm/wardrik/definitions.html).

      children = [
        {MyApp.AgentRuntime,
         capabilities: [
           web_search: {WardrikBrave, brave: MyApp.Brave},
           deep_research:
             {WardrikResearch, angles: [%{angle: "pricing", prompt: "Think like an analyst."}]}
         ]}
      ]

      Wardrik.Agent.define(scope, "agt_analyst",
        model: "anthropic:claude-haiku-4-5",
        tools: ["web_search", "deep_research"]
      )

  If you use `WardrikCore` without Wardrik, put the same entries in the agent's `:capabilities`.

    * Each angle gets a subagent on the agent's model, middleware and tools.
    * Configure a search tool to retrieve external sources during research.
    * A failed angle is reported as a gap. The call fails only when every angle does.

  ## Options

    * `:angles` - each `%{angle: name}`, with an optional `:prompt` for that researcher. Five
      general angles unless set. The agent may pass its own for one call.
    * `:max_concurrency` - researchers running at once. `5` unless set.
    * `:timeout` - milliseconds one researcher may take. 8 minutes unless set.
    * `:max_rounds` - model calls one researcher may make. `12` unless set.
  """

  @behaviour Wardrik.Capability

  @impl Wardrik.Capability
  def tools(_context, opts), do: [WardrikResearch.Deep.tool(opts)]
end
