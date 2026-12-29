defmodule WardrikDaemon.Capabilities do
  @moduledoc """
  The tools the daemon offers agents by name.

      tools: [run_lua, web_search, deep_research, agent_create, org_agent_create, settings, help]

    * `run_lua` - Lua in a sandbox that calls the agent's other tools and runs scripts from its
      files. See `WardrikLua` and `WardrikDaemon.LuaLibrary`.
    * `web_search` - searches the web with the service that `services.web_search` names, or with Brave. See
      `WardrikDaemon.SearchService` and `WardrikBrave`.
    * `deep_research` - researches a topic with subagents. See `WardrikResearch`.
    * `agent_create` - makes a worker for whoever the agent works for. See
      `WardrikDaemon.CreateAgent`.
    * `org_agent_create` - makes a worker for the agent's whole org, when a person asks for one.
    * `settings` - reads and adds MCP servers, notify targets and OAuth apps, and asks a person to
      seal secrets. See `WardrikDaemon.SettingsTools`.
    * `help` - answers from the documentation and this deployment's files, and runs the doctor's
      checks. See `WardrikDaemon.HelpTools`.

  `config.yaml`'s `harnesses` add a tool each, by name, and its `computers` a tool group each. See
  `WardrikDaemon.Harnesses` and `WardrikDaemon.Computers`.
  """

  @web_search """
  Search the web and get back the passages that bear on your query from the pages found, ready to read, not a list of links.

  Use it for anything you'd otherwise guess at: current facts, real companies and their prices, numbers, recent events, anything after your training. Prefer one specific query per thing you need over one broad query covering several.

  Answers each source's URL, title, passages, and the page's date where it's known. No results means nothing relevant was found, not that the search failed.
  """

  @doc """
  Returns the tools by name, in the shape that Wardrik's `:capabilities` option takes. `daemon`
  is the map the dashboard and HTTP API read: `:wardrik`, `:store`, `:orgs`, `:config`, `:dirs`,
  `:env` and `:web`.
  """
  @spec all(map()) :: keyword()
  def all(%{wardrik: wardrik, store: store, config: config} = daemon),
    do: [
      run_lua: {WardrikLua, library: {WardrikDaemon.LuaLibrary, []}},
      web_search:
        {Wardrik.Search,
         name: "web_search",
         description: @web_search,
         backend: choose_backend(config.services, wardrik)},
      deep_research: WardrikResearch,
      agent_create: {WardrikDaemon.CreateAgent, wardrik: wardrik, store: store},
      org_agent_create: {WardrikDaemon.CreateAgent, wardrik: wardrik, store: store, for: :org},
      settings: {WardrikDaemon.SettingsTools, daemon: daemon},
      help: {WardrikDaemon.HelpTools, daemon: daemon}
    ]

  defp choose_backend(%{web_search: service}, wardrik),
    do: {WardrikDaemon.SearchService, wardrik: wardrik, service: service}

  defp choose_backend(_services, wardrik), do: {WardrikBrave, brave: brave(wardrik)}

  @doc "Says how to give `web_search` a key, for its description and its error while it has none."
  @spec brave_help() :: String.t()
  def brave_help,
    do:
      "To turn it on, a person seals a Brave Search API key with `wardrik vault put BRAVE_API_KEY --for api_key`. It works at once. Keys are at https://brave.com/search/api/."

  @doc "Returns the name `WardrikBrave` runs under for `wardrik`, such as `MyWardrik.Brave`."
  @spec brave(atom()) :: atom()
  def brave(wardrik), do: Module.concat(wardrik, Brave)
end
