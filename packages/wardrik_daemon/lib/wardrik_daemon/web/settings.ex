defmodule WardrikDaemon.Web.Settings do
  @moduledoc false

  # Gives the dashboard's MCP servers, notify targets, OAuth apps, computers, APIs and channels pages the daemon's own,
  # through WardrikDaemon.Settings. The router passes each page's options:
  #
  #   * `:kind` - `servers`, `notify_targets`, `oauth_apps`, `computers`, `apis` or `channels`.
  #   * `:columns` and `:common` - what the page shows.

  @behaviour WardrikWeb.Settings

  alias WardrikDaemon.Operations
  alias WardrikDaemon.Settings
  alias WardrikDaemon.Web.Endpoint

  @impl true
  def owners(scope, _opts), do: Settings.owners(daemon(), scope)

  @impl true
  def list(scope, owner, opts) do
    operations = build_operations(scope)

    with {:ok, items} <- Settings.list(operations, opts[:kind], owner),
         do: {:ok, Enum.map(items, &show/1)}
  end

  @impl true
  def columns(opts), do: opts[:columns]

  @impl true
  def schema(opts), do: Settings.input(opts[:kind])

  @impl true
  def common(opts), do: opts[:common]

  @impl true
  def save_tool(opts), do: WardrikDaemon.SettingsTools.save_tool(opts[:kind])

  @impl true
  def put(scope, owner, input, opts) do
    scope
    |> build_operations()
    |> Settings.put(opts[:kind], owner, input)
  end

  @impl true
  def test_label(opts), do: Settings.test_label(opts[:kind])

  @impl true
  def test(scope, owner, name, opts) do
    scope
    |> build_operations()
    |> Settings.test(opts[:kind], owner, name)
  end

  @impl true
  def remove(scope, owner, name, opts) do
    scope
    |> build_operations()
    |> Settings.remove(opts[:kind], owner, name)
  end

  defp build_operations(scope), do: Operations.new(daemon(), scope)

  defp show(item) do
    input = Map.put(item["settings"] || item, "name", item["name"])

    item
    |> Map.put("input", input)
    |> Map.replace_lazy("secret", &secret_name/1)
  end

  defp secret_name(%{"name" => name}), do: name

  @doc false
  @spec daemon() :: map()
  def daemon, do: Endpoint.config(:daemon)
end
