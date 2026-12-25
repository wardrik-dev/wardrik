defmodule WardrikDaemon.Settings do
  @moduledoc """
  Lists, saves and removes an owner's MCP servers, notify targets, OAuth apps, computers, APIs and
  channels: what
  `config.yaml` sets, and what was saved at runtime. The dashboard's settings pages and the
  `settings` tools use it. See `WardrikDaemon.SettingsTools`.

  | Kind | Operations | Checked as |
  | --- | --- | --- |
  | `servers` | Wardrik's `servers.*` | `mcp_server` |
  | `notify_targets` | Wardrik's `notify_targets.*` | `notify_target` |
  | `oauth_apps` | Wardrik's `providers.*` | `provider` |
  | `computers` | the daemon's `computers.*` | `computer` |
  | `apis` | the daemon's `apis.*` | `api` |
  | `channels` | the daemon's `channels.*` | `channel` |

  Each function runs the operation for the caller in `WardrikDaemon.Operations`, so it checks
  `read`, `put` or `delete` on the owner's kind, as the HTTP API does.
  """

  alias Wardrik.Error
  alias WardrikDaemon.Operations
  alias WardrikDaemon.Owners

  @kinds %{
    "servers" => %{operation: "servers"},
    "notify_targets" => %{operation: "notify_targets", listed: "targets"},
    "oauth_apps" => %{operation: "providers"},
    "computers" => %{operation: "computers", test: "prepare"},
    "apis" => %{operation: "apis"},
    "channels" => %{operation: "channels"}
  }

  @typedoc "The Wardrik's `:wardrik` name, the daemon's `:store`, and `:config`."
  @type daemon() :: %{
          required(:wardrik) => atom(),
          required(:store) => Wardrik.Store.t(),
          required(:config) => WardrikDaemon.Config.t(),
          optional(atom()) => term()
        }

  @typedoc "One of `servers`, `notify_targets`, `oauth_apps`, `computers`, `apis` or `channels`."
  @type kind() :: String.t()

  @doc "Returns the kinds, in the order the dashboard shows them."
  @spec kinds() :: [kind()]
  def kinds, do: ~w(servers notify_targets oauth_apps computers apis channels)

  @doc "Returns the JSON Schema of the input that saves one of `kind`, without its owner."
  @spec input(kind()) :: map()
  def input(kind) do
    %{operation: operation} = @kinds[kind]
    id = operation <> ".put"

    %{input: %{"properties" => properties, "required" => required} = input} =
      Operations.get(id) || WardrikProtocol.operation(id)

    %{
      input
      | "properties" => Map.delete(properties, "owner"),
        "required" => List.delete(required, "owner")
    }
  end

  @doc "Returns the owners `scope` may choose from: the deployment's org, each org, the person, and the deployment."
  @spec owners(daemon(), Wardrik.Scope.t()) :: [String.t()]
  def owners(%{config: config}, scope) do
    person = if Owners.user?(scope.principal.id), do: [scope.principal.id], else: []
    Enum.uniq([config.org | Enum.sort(Map.keys(config.orgs))] ++ person ++ ["deployment"])
  end

  @doc """
  Lists the owner's settings of `kind`. A notify target's signing secret is listed by name, and
  each one `config.yaml` sets has `"source" => "config"`.
  """
  @spec list(Operations.t(), kind(), String.t()) :: {:ok, [map()]} | {:error, Error.t()}
  def list(operations, kind, owner) do
    %{operation: operation} = settings = @kinds[kind]
    listed = Map.get(settings, :listed, operation)

    with {:ok, %{^listed => items}} <-
           Operations.run(operations, operation <> ".list", %{"owner" => owner}),
         do: {:ok, items}
  end

  @doc "Adds one of `kind` to the owner, or replaces the one with the same name."
  @spec put(Operations.t(), kind(), String.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def put(operations, kind, owner, input) do
    %{operation: operation} = @kinds[kind]
    input = Map.put(input, "owner", owner)
    Operations.run(operations, operation <> ".put", input)
  end

  @doc """
  Returns the label of the button that tests one of `kind`, or `nil` when `kind` has no test. A
  computer's test prepares it.
  """
  @spec test_label(kind()) :: String.t() | nil
  def test_label(kind) do
    if Map.has_key?(@kinds[kind], :test), do: "Test"
  end

  @doc """
  Tests the owner's `name` of `kind`, and returns what worked. Testing a computer prepares it, so
  its computers start in seconds. If its setup fails, the error has what the setup printed.
  """
  @spec test(Operations.t(), kind(), String.t(), String.t()) ::
          {:ok, String.t()} | {:error, Error.t()}
  def test(operations, kind, owner, name) do
    %{operation: operation, test: test} = @kinds[kind]
    input = %{"owner" => owner, "name" => name}

    with {:ok, _tested} <- Operations.run(operations, "#{operation}.#{test}", input),
         do: {:ok, "#{name} works. Its computers start in seconds."}
  end

  @doc "Removes the owner's `name` of `kind`."
  @spec remove(Operations.t(), kind(), String.t(), String.t()) :: :ok | {:error, Error.t()}
  def remove(operations, kind, owner, name) do
    %{operation: operation} = @kinds[kind]
    input = %{"owner" => owner, "name" => name}
    with {:ok, _removed} <- Operations.run(operations, operation <> ".remove", input), do: :ok
  end
end
