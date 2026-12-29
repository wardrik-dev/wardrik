defmodule WardrikComputer do
  @moduledoc """
  Gives agents computers to work on. An agent can run commands, start an app, look at it and share
  a screenshot, without touching the machine that your own app runs on.

  Each piece of work gets a computer of its own, which starts from a template that you describe,
  like a CI job that starts from an image. The agent deletes the computer when the work is done.
  An adapter says where the computers run, such as `WardrikComputer.Sprites` or
  `WardrikComputer.Kubernetes`.

  Start `WardrikComputer` beside your runtime, and list it as a capability. A capability is a
  named set of tools that an agent's definition can ask for: see [Define
  agents](https://hexdocs.pm/wardrik/definitions.html).

      children = [
        {WardrikComputer,
         name: MyApp.Computers,
         adapter: {WardrikComputer.Sprites, token: System.fetch_env!("SPRITES_TOKEN")},
         templates: [
           app: [
             image: "mcr.microsoft.com/playwright:v1.66.0-noble",
             setup: ["apt-get update && apt-get install -y postgresql"]
           ]
         ]},
        {MyApp.AgentRuntime,
         capabilities: [computer: {WardrikComputer, name: MyApp.Computers, template: :app}]}
      ]

      Wardrik.Agent.define(scope, "agt_builder",
        model: "anthropic:claude-haiku-4-5",
        tools: ["computer"]
      )

  If you use `WardrikCore` without Wardrik, put the same entry in the agent's `:capabilities`.

  ## Tools

  Every tool takes `work`, a short name such as `fix-login`. The same name in the same conversation
  finds the same computer. The first call with a new name creates it.

    * `computer_run` runs a shell command and returns its exit status and output.
    * `computer_write` writes a file.
    * `computer_view` shows the model an image, such as a screenshot.
    * `computer_share` gives an image or video a link that others can open. It needs `:storage`.
    * `computer_serve` starts an app and returns its URL.
    * `computer_delete` deletes the computer.

  ## What to know

    * A command runs once for each call the model makes. If Wardrik restarts while a command runs,
      the call waits for the same command again.
    * Output and images carry the label `"outside"`, because strangers may have written what a
      command prints.
    * Agents are told to say in a pull request what they checked, what they saw, and what they
      didn't test. With `:storage`, they're also told to add a screenshot or video of a change
      that can be seen.
    * A policy rule can match a command's text, but a command can be rewritten to avoid a rule. To
      limit what a computer reaches, set the template's `:network`.
    * Cancelling a turn doesn't stop a command that already runs.
    * A computer not used for the `:unused` time is deleted, with its files.

  ## Telemetry

    * `[:wardrik_computer, :sweep]` after each sweep. Measurements: `:removed`. Metadata:
      `:computers` (the name), `:removed` (the IDs).
  """

  @behaviour Wardrik.Capability
  use Supervisor

  alias WardrikComputer.Computer
  alias WardrikComputer.Sweep
  alias WardrikComputer.Template
  alias WardrikComputer.Tools

  @options NimbleOptions.new!(
             name: [
               type: :atom,
               required: true,
               doc: "The name agents and functions use to find it."
             ],
             adapter: [
               type: {:tuple, [:atom, :any]},
               required: true,
               doc:
                 "A `{module, opts}` tuple that says where computers run. See `WardrikComputer.Adapter`."
             ],
             templates: [
               type: {:list, {:tuple, [{:or, [:atom, :string]}, :keyword_list]}},
               default: [],
               doc:
                 "What computers start as, each a name and options. See `WardrikComputer.Template`."
             ],
             storage: [
               type: {:or, [{:tuple, [:atom, :keyword_list]}, nil]},
               default: nil,
               doc:
                 "A `{module, opts}` tuple that says where images and videos that agents share are kept. Without it, agents get no tool to share them. See `WardrikComputer.Bucket`."
             ],
             longest_command: [
               type: :pos_integer,
               default: :timer.minutes(30),
               doc: "The most milliseconds a command may ask for."
             ],
             unused: [
               type: {:or, [:pos_integer, {:in, [:infinity]}]},
               default: :timer.hours(24 * 7),
               doc:
                 "Milliseconds a computer stays after its last use, or `:infinity`. See `sweep/1`."
             ],
             sweep: [
               type: {:or, [:pos_integer, {:in, [:infinity]}]},
               default: :timer.hours(6),
               doc: "Milliseconds between sweeps, or `:infinity`. The first runs at start."
             ]
           )

  @doc """
  Starts `WardrikComputer`. A computer starts when a call first needs it.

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
    templates =
      Map.new(opts[:templates], fn {name, template} ->
        {to_string(name), Template.new!(name, template)}
      end)

    settings =
      opts
      |> Map.new()
      |> Map.put(:templates, templates)

    children = [
      {Registry, keys: :unique, name: registry(opts[:name]), meta: [settings: settings]}
      | Sweep.children(settings)
    ]

    Supervisor.init(children, strategy: :rest_for_one)
  end

  @doc """
  Returns the tools for a template's computers.

  ## Options

    * `:name` - required. The `WardrikComputer` name.
    * `:template` - required. The name of the template the agent's computers start from.
    * `:prefix` - what each tool's name starts with. `"computer_"` unless set. Give an agent with
      computers from two templates a different one for each.
  """
  @impl Wardrik.Capability
  def tools(_context, opts) do
    computers = Keyword.fetch!(opts, :name)

    name =
      opts
      |> Keyword.fetch!(:template)
      |> to_string()

    %{templates: templates} = fetch_settings(computers)
    build_tools(computers, Map.fetch!(templates, name), Keyword.take(opts, [:prefix]))
  end

  @doc """
  Returns the tools for the computers of a template that isn't one of the `:templates`. Use it
  when people save templates while your app runs.

      template = WardrikComputer.Template.new!("api", image: "node:24-bookworm")
      WardrikComputer.build_tools(MyApp.Computers, template, prefix: "api_")

  ## Options

    * `:prefix` - what each tool's name starts with. `"computer_"` unless set.
  """
  @spec build_tools(atom(), Template.t(), prefix: String.t()) :: [Wardrik.Tool.t()]
  def build_tools(computers, %Template{} = template, opts \\ []) do
    prefix = Keyword.get(opts, :prefix, "computer_")

    computers
    |> fetch_settings()
    |> Tools.new(template, prefix)
  end

  @doc """
  Prepares the computers of `template`, so that the next one starts in seconds. The first
  computer of a template otherwise prepares them, and waits while the setup runs.

      template = WardrikComputer.Template.new!("api", image: "node:24-bookworm", setup: ["npm i -g pnpm"])
      WardrikComputer.prepare(MyApp.Computers, template)
      #=> :ok

  If the setup fails, the error says which command failed and what it printed. Preparing a
  template that is already prepared returns `:ok` at once. If two callers prepare the same
  template, both wait for the same setup.
  """
  @spec prepare(atom(), Template.t()) :: :ok | {:error, String.t()}
  def prepare(computers, %Template{} = template) do
    %{adapter: {module, opts}} = fetch_settings(computers)
    computer = Computer.for_machine("prepare", template)

    with :ok <- module.open(computer, opts),
         do: module.delete(computer.id, opts)
  end

  @doc """
  Deletes each computer not used for the `:unused` time. Returns the IDs of those it deleted.

      WardrikComputer.sweep(MyApp.Computers)
      #=> {:ok, ["fix-login-1f0c9a7be2d45c31"]}

  Prepared computers that templates start from are deleted too. The next computer prepares one
  again.
  """
  @spec sweep(atom()) :: {:ok, [String.t()]} | {:error, String.t()}
  def sweep(computers) do
    computers
    |> fetch_settings()
    |> Sweep.run()
  end

  @doc false
  @spec read_runner(keyword()) :: %{
          adapter: WardrikComputer.Adapter.entry(),
          template: Template.t()
        }
  def read_runner(opts) do
    %{adapter: adapter, templates: templates} =
      opts
      |> Keyword.fetch!(:name)
      |> fetch_settings()

    name =
      opts
      |> Keyword.fetch!(:template)
      |> to_string()

    %{adapter: adapter, template: Map.fetch!(templates, name)}
  end

  defp fetch_settings(computers) do
    registry = registry(computers)
    {:ok, settings} = Registry.meta(registry, :settings)
    settings
  end

  defp registry(computers), do: Module.concat(computers, Registry)
end
