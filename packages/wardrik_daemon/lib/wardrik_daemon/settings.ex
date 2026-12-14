defmodule WardrikDaemon.Settings do
  @moduledoc """
  Lists, saves and removes an owner's MCP servers, notify targets and OAuth apps: what
  `config.yaml` sets, and what was saved at runtime. The dashboard's settings pages and the
  `settings` tools use it. See `WardrikDaemon.SettingsTools`.

  | Kind | Operations | Checked as |
  | --- | --- | --- |
  | `servers` | Wardrik's `servers.*` | `mcp_server` |
  | `notify_targets` | Wardrik's `notify_targets.*` | `notify_target` |
  | `oauth_apps` | Wardrik's `providers.*` | `provider` |

  Each runs Wardrik's operation as the scope, so it checks `read`, `put` or `delete` on the
  owner's kind, as the HTTP API does.
  """

  alias Wardrik.Error
  alias WardrikDaemon.Owners

  @kinds %{
    "servers" => %{operation: "servers"},
    "notify_targets" => %{operation: "notify_targets", listed: "targets"},
    "oauth_apps" => %{operation: "providers"}
  }

  @typedoc "The Wardrik's `:wardrik` name, the daemon's `:store`, and `:config`."
  @type daemon() :: %{
          required(:wardrik) => atom(),
          required(:store) => Wardrik.Store.t(),
          required(:config) => WardrikDaemon.Config.t(),
          optional(atom()) => term()
        }

  @typedoc "One of `servers`, `notify_targets` or `oauth_apps`."
  @type kind() :: String.t()

  @doc "Returns the kinds, in the order the dashboard shows them."
  @spec kinds() :: [kind()]
  def kinds, do: ~w(servers notify_targets oauth_apps)

  @doc "Returns the JSON Schema of the input that saves one of `kind`, without its owner."
  @spec input(kind()) :: map()
  def input(kind) do
    %{operation: operation} = @kinds[kind]

    %{input: %{"properties" => properties, "required" => required} = input} =
      WardrikProtocol.operation(operation <> ".put")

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
  @spec list(Wardrik.Scope.t(), kind(), String.t()) :: {:ok, [map()]} | {:error, Error.t()}
  def list(scope, kind, owner) do
    %{operation: operation} = settings = @kinds[kind]
    listed = Map.get(settings, :listed, operation)

    with {:ok, %{^listed => items}} <-
           Wardrik.run(scope, operation <> ".list", %{"owner" => owner}),
         do: {:ok, Enum.map(items, &encode_item/1)}
  end

  @doc "Adds one of `kind` to the owner, or replaces the one with the same name."
  @spec put(Wardrik.Scope.t(), kind(), String.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def put(scope, kind, owner, input) do
    %{operation: operation} = @kinds[kind]

    with {:ok, saved} <- Wardrik.run(scope, operation <> ".put", Map.put(input, "owner", owner)),
         do: {:ok, encode_item(saved)}
  end

  @doc "Removes the owner's `name` of `kind`."
  @spec remove(Wardrik.Scope.t(), kind(), String.t(), String.t()) :: :ok | {:error, Error.t()}
  def remove(scope, kind, owner, name) do
    %{operation: operation} = @kinds[kind]
    input = %{"owner" => owner, "name" => name}
    with {:ok, _removed} <- Wardrik.run(scope, operation <> ".remove", input), do: :ok
  end

  # A notify target names its signing secret as %{"name" => name}.
  defp encode_item(item) do
    Map.new(item, fn
      {"secret", %{"name" => name}} -> {"secret", name}
      pair -> pair
    end)
  end
end
