defmodule WardrikResearch do
  @moduledoc """
  Gives agents deep research through the `deep_research` tool.

  Application integration fragment. Start the required processes before calling these functions.
  See the [package README](https://github.com/wardrik-dev/wardrik/tree/main/extensions/wardrik_research#readme) for complete setup.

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
