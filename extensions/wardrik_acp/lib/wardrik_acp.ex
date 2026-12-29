defmodule WardrikACP do
  @moduledoc """
  Lets your agents hand programming work to a coding agent, such as Claude Code. Your agent
  describes the task, the coding agent edits the code in a branch of its own, and your agent gets
  back the branch and its commits.

  Use it when an agent should fix a bug or write a feature in a repository. Each task gets its own
  git worktree, so several tasks can run at once without touching each other's files. When the
  coding agent asks for permission, such as to run a command, your agent's policy decides.

  Wardrik starts the coding agent as a program and talks to it over the Agent Client Protocol
  (ACP). Start `WardrikACP` beside your runtime, and list it as a capability. A capability is a
  named set of tools that an agent's definition can ask for: see [Define
  agents](https://hexdocs.pm/wardrik/definitions.html).

      children = [
        {WardrikACP,
         name: MyApp.ACP,
         worktrees: "/var/lib/my_app/worktrees",
         checkouts: [billing: "/srv/billing"],
         harnesses: [claude: [command: "claude-agent-acp"]]},
        {MyApp.AgentRuntime,
         capabilities: [coding: {WardrikACP, name: MyApp.ACP, harnesses: [:claude]}],
         policy: [ask: ["claude/execute"]]}
      ]

      Wardrik.Agent.define(scope, "builder",
        model: "anthropic:claude-haiku-4-5",
        tools: ["coding"]
      )

  If you use `WardrikCore` without Wardrik, put the same entry in the agent's `:capabilities`. To
  ask before `claude/execute`, add `Wardrik.Policy.Middleware` to its `:middleware`.

    * The model sees a tool named `claude`. Its arguments are `task`, `work` and, when there
      are checkouts, an optional `checkout`.
    * Each `work` name has its own worktree, branch and session. Calling it again continues them.
    * Without a checkout, the work has a scratch directory of its own in `worktrees`, with no
      repository. With no checkouts at all, every call works this way.
    * Each permission request from the coding agent runs through the agent's middleware as a tool
      call named `claude__execute`, `claude__edit`, and so on, by ACP tool kind. Its arguments
      are the request's `rawInput`.
    * A request that parks parks the call. Answer it by the call's ID.
    * The answer lists the branch, its commits, and the coding agent's last message. Work
      without a checkout lists its directory in place of the branch and commits.
    * Harness options are in `WardrikACP.Harness`.

  ## Telemetry

    * `[:wardrik_acp, :sweep]` after each sweep. Measurements: `:removed`. Metadata: `:acp`,
      `:removed` (the paths).

    * `[:wardrik_acp, :update]` for each session update. Metadata: `:agent_id`, `:span`,
      `:harness`, `:update` (the ACP `SessionUpdate` map).
  """

  @behaviour Wardrik.Capability
  use Supervisor

  alias WardrikACP.Checkout
  alias WardrikACP.Connection
  alias WardrikACP.Harness
  alias WardrikACP.Sweep

  @options NimbleOptions.new!(
             name: [
               type: :atom,
               required: true,
               doc: "The name agents and functions use to find it."
             ],
             harnesses: [
               type: {:list, {:tuple, [{:or, [:atom, :string]}, :keyword_list]}},
               default: [],
               doc: "Coding agents, each a name and options. See `WardrikACP.Harness`."
             ],
             checkouts: [
               type:
                 {:list, {:tuple, [{:or, [:atom, :string]}, {:or, [:string, :keyword_list]}]}},
               default: [],
               doc:
                 "Git repositories that coding agents work in, each a name and a path or options. See `WardrikACP.Checkout`."
             ],
             sweep: [
               type: {:or, [:pos_integer, {:in, [:infinity]}]},
               default: :timer.hours(24),
               doc:
                 "Milliseconds between sweeps, or `:infinity`. The first runs at start. See `sweep/1`."
             ],
             scratch: [
               type: {:or, [:pos_integer, {:in, [:infinity]}]},
               default: :timer.hours(24 * 7),
               doc:
                 "Milliseconds a scratch directory stays after its last call, or `:infinity`. See `sweep/1`."
             ],
             worktrees: [
               type: :string,
               required: true,
               doc: "The directory for worktrees and scratch directories, one per piece of work."
             ]
           )

  @doc """
  Starts `WardrikACP`. Coding agents start when a call first needs them.

  ## Options

  #{NimbleOptions.docs(@options)}
  """
  @spec start_link(keyword()) :: Supervisor.on_start()
  def start_link(opts) do
    opts = NimbleOptions.validate!(opts, @options)
    Supervisor.start_link(__MODULE__, opts, name: opts[:name])
  end

  @impl Supervisor
  def init(opts) do
    settings = %{
      acp: opts[:name],
      harnesses:
        Map.new(opts[:harnesses], fn {name, harness} ->
          {to_string(name), Harness.new!(name, harness)}
        end),
      checkouts:
        Map.new(opts[:checkouts], fn {name, checkout} ->
          {to_string(name), Checkout.new!(name, checkout)}
        end),
      worktrees: Path.expand(opts[:worktrees]),
      sweep: opts[:sweep],
      scratch: opts[:scratch]
    }

    children = [
      {Registry,
       keys: :unique, name: Connection.registry(opts[:name]), meta: [settings: settings]},
      {DynamicSupervisor, name: Connection.supervisor(opts[:name])}
    ]

    children = if settings.sweep == :infinity, do: children, else: children ++ [{Sweep, settings}]

    Supervisor.init(children, strategy: :rest_for_one)
  end

  @doc """
  Removes each worktree whose work is in its checkout's `base`, with its branch, and each scratch
  directory not used for the `scratch` time. Returns the paths removed.

      WardrikACP.sweep(MyApp.ACP)
      #=> ["/var/lib/my_app/worktrees/claude/billing/builder/_/fix-login"]

    * Work is in the base when merging the branch would change nothing: merged, squashed or
      cherry-picked.
    * A worktree or scratch directory stays while a call uses its coding agent and while a request
      waits. A worktree also stays while it has changes or untracked files. An idle coding agent
      is stopped first.
    * With `fetch: true`, the checkout runs `git fetch` first.
  """
  @spec sweep(atom()) :: [Path.t()]
  def sweep(acp) do
    registry = Connection.registry(acp)
    {:ok, settings} = Registry.meta(registry, :settings)
    Sweep.run(settings)
  end

  @doc """
  Returns a tool for each of the named coding agents.

  ## Options

    * `:name` - required. The `WardrikACP` name.
    * `:harnesses` - required. A coding agent's name or a list of them, such as `:claude`.
    * `:checkouts` - the checkouts the tools may work in. All of them by default. Work outside
      a checkout is always offered.
  """
  @impl Wardrik.Capability
  def tools(_context, opts) do
    acp = Keyword.fetch!(opts, :name)
    registry = Connection.registry(acp)
    {:ok, settings} = Registry.meta(registry, :settings)

    checkouts =
      opts
      |> Keyword.get(:checkouts, Map.keys(settings.checkouts))
      |> Enum.map(&to_string/1)

    opts
    |> Keyword.fetch!(:harnesses)
    |> List.wrap()
    |> Enum.map(
      &WardrikACP.Tool.new(settings, Map.fetch!(settings.harnesses, to_string(&1)), checkouts)
    )
  end
end
