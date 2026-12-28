defmodule WardrikDaemon.OwnedAPIs do
  @moduledoc """
  The HTTP APIs that orgs and people save for their agents while the daemon runs.

      operations = WardrikDaemon.Operations.new(daemon, scope)

      {:ok, %{"name" => "github"}} =
        WardrikDaemon.OwnedAPIs.put(operations, %{
          "owner" => "acme",
          "name" => "github",
          "openapi" => "https://api.example.com/openapi.json",
          "base_url" => "https://api.example.com",
          "auth" => [%{"scheme" => "token", "key" => "EXAMPLE_TOKEN"}]
        })

    * An agent gets a saved API's tools when its definition lists the API's name in `tools`. Each
      tool is named `<api>__<operation>`, such as `github__issues_list`.
    * For each name, an agent gets its owner's API. If its owner has none, it gets the one that
      another owner lets its owner use through `WardrikDaemon.Authorizer`'s `api.use`. If there is
      none, it gets the deployment's.
    * A saved API can't have the name of a tool in the deployment's configuration, such as one of
      `config.yaml`'s `rest`.
    * Its description is read from a URL when it's saved, so a description that doesn't read is
      refused. A file path works only in `config.yaml`. See `WardrikDaemon.Rest`.
    * Its keys are API keys that its owner holds, whoever the agent works for. Its credentials are
      tokens of the person that the agent works for. See `WardrikDaemon.OwnerSources`.

  `WardrikDaemon.Operations` checks who may call these functions.
  """

  @behaviour Wardrik.Owned
  @behaviour Wardrik.Format
  @behaviour Wardrik.Capability
  @behaviour WardrikDaemon.SavedTools

  alias Wardrik.Error
  alias Wardrik.Owned
  alias Wardrik.Principal
  alias WardrikDaemon.Config
  alias WardrikDaemon.Config.Sources
  alias WardrikDaemon.Operations
  alias WardrikDaemon.OwnerSources
  alias WardrikDaemon.Rest
  alias WardrikDaemon.SavedTool
  alias WardrikDaemon.SavedTools

  @use {"api.use", :api}
  @fields ~w(openapi discovery base_url auth schemes headers argument_headers only read_only
             idempotent timeout max_result_bytes max_schema_bytes trusted)
  @lists %{
    "auth" => "scheme",
    "schemes" => "name",
    "headers" => "name",
    "argument_headers" => "name"
  }

  @impl Wardrik.Owned
  def kind, do: "apis"

  @impl SavedTools
  def use, do: @use

  @impl Wardrik.Format
  def version, do: 1

  @impl Wardrik.Format
  defdelegate dump(api), to: SavedTools

  @impl Wardrik.Format
  defdelegate load(version, data), to: SavedTools

  @impl Wardrik.Capability
  def tools(context, %{rest: rest, saved: saved, auth: auth, headers: headers}) do
    case Rest.fetch_saved(rest, saved) do
      {:ok, api} -> WardrikRest.tools(context, apis: [%{api | auth: auth, headers: headers}])
      {:error, _reason} -> []
    end
  end

  @impl SavedTools
  @doc """
  Lists the owner's APIs. The deployment's include those that `config.yaml` names. Each lists the
  agents that use it, of those the caller may read.
  """
  @spec list(Operations.t(), String.t()) :: {:ok, map()}
  def list(%Operations{} = operations, owner) do
    tools = SavedTools.new(__MODULE__, operations)

    saved =
      tools
      |> SavedTools.fetch_wardrik()
      |> Owned.own(__MODULE__, owner)
      |> Enum.map(&SavedTools.show(tools, &1))

    {:ok, %{"apis" => list_declared(tools, owner) ++ saved}}
  end

  @impl SavedTools
  @doc """
  Saves the owner's API `"name"`, or replaces it, once its description reads. Running agents that use
  the API apply the new version from their next turn. Saving it again reads its description again.
  """
  @spec put(Operations.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def put(%Operations{daemon: daemon} = operations, %{"owner" => owner, "name" => name} = input) do
    tools = SavedTools.new(__MODULE__, operations)
    wardrik = SavedTools.fetch_wardrik(tools)
    fields = Map.take(input, @fields)
    previous = Owned.get(wardrik, __MODULE__, Owned.reference(owner, name))

    with :ok <- SavedTools.check_free(tools, name),
         :ok <- check_names(fields),
         {:ok, entry} <- read_entry(name, fields),
         {:ok, references} <- check_sources(OwnerSources.new(wardrik, owner), entry),
         :ok <- read_description(daemon, {name, entry}),
         api = %SavedTool{owner: owner, name: name, fields: fields, references: references},
         :ok <- Owned.put(wardrik, __MODULE__, api) do
      :ok = forget_unused(tools, previous)
      SavedTools.record_saved(tools, api)
      :ok = SavedTools.refresh_agents(tools, name)
      {:ok, SavedTools.show(tools, api)}
    end
  end

  @impl SavedTools
  @doc "Removes one of the owner's APIs, unless an agent uses it. Returns the API as it was."
  @spec remove(Operations.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def remove(%Operations{} = operations, %{"owner" => owner, "name" => name} = input) do
    tools = SavedTools.new(__MODULE__, operations)
    wardrik = SavedTools.fetch_wardrik(tools)

    with {:ok, api} <- SavedTools.fetch(tools, input),
         :ok <- SavedTools.check_unused(tools, api),
         :ok <- Owned.delete(wardrik, __MODULE__, owner, name) do
      :ok = forget_unused(tools, api)
      SavedTools.record_removed(tools, api)
      :ok = SavedTools.refresh_agents(tools, name)
      {:ok, SavedTools.show(tools, api)}
    end
  end

  @doc """
  Returns the saved APIs that `principal`'s agents may use, by name, in the shape that
  `Wardrik.Resolved`'s `:capabilities` takes. It leaves out a name that more than one other owner
  offers, and a name that the deployment's configuration now uses.
  """
  @spec list_reached(Wardrik.t(), Principal.t()) :: %{String.t() => {module(), map()}}
  def list_reached(wardrik, principal) do
    saved = Owned.all(wardrik, __MODULE__)

    for {name, named} <- Enum.group_by(saved, & &1.name),
        not Map.has_key?(wardrik.capabilities, name),
        %{} = api <- [Owned.choose(wardrik, principal, named, @use)],
        {:ok, capability} <- [build_capability(wardrik, api)],
        into: %{},
        do: {name, {__MODULE__, capability}}
  end

  defp build_capability(wardrik, %{name: name, fields: fields} = api) do
    with {:ok, entry} <- read_entry(name, fields),
         do: {:ok, give_sources(OwnerSources.new(wardrik, api.owner), {api, entry})}
  end

  defp give_sources(sources, {api, %Config.Rest{} = entry}) do
    [auth, headers] =
      for key <- [:auth, :headers] do
        referred =
          entry.options
          |> Keyword.get(key, %{})
          |> Sources.refer(api.references)

        OwnerSources.give_keys(sources, referred)
      end

    %{
      rest: Rest.name(sources.wardrik.name),
      saved: {api.name, entry},
      auth: auth,
      headers: headers
    }
  end

  defp read_entry(name, fields) do
    section = %{name => to_config(fields)}

    with {:ok, [{^name, entry}]} <- read_section(section),
         :ok <- check_url(entry),
         do: {:ok, entry}
  end

  defp read_section(section) do
    case Config.Rest.read(section) do
      {:ok, apis} -> {:ok, apis}
      {:error, message} -> {:error, Error.new(:invalid_request, message)}
    end
  end

  defp check_url(%Config.Rest{reader: reader, location: location}) do
    if URI.parse(location).scheme in ["http", "https"],
      do: :ok,
      else:
        {:error,
         Error.new(
           :invalid_request,
           "#{reader} is the URL of the API's description. A file path works only in config.yaml."
         )}
  end

  defp to_config(fields), do: Map.new(fields, &convert_field/1)

  defp convert_field({"auth", auth}),
    do: {"auth", Map.new(auth, fn item -> {item["scheme"], Map.delete(item, "scheme")} end)}

  defp convert_field({"schemes", schemes}),
    do: {"schemes", Map.new(schemes, &{&1["name"], convert_place(&1)})}

  defp convert_field({"headers", headers}),
    do: {"headers", Map.new(headers, &{&1["name"], convert_header(&1)})}

  defp convert_field({"argument_headers", headers}),
    do: {"argument_headers", Map.new(headers, &{&1["name"], &1["description"]})}

  defp convert_field(field), do: field

  defp convert_place(%{"in" => "bearer"}), do: "bearer"
  defp convert_place(%{"in" => place, "parameter" => parameter}), do: %{place => parameter}
  defp convert_place(other), do: other

  defp convert_header(%{"value" => value}), do: value
  defp convert_header(header), do: Map.delete(header, "name")

  defp check_names(fields) do
    repeated =
      for {field, key} <- @lists,
          name <- find_repeated(fields, {field, key}),
          do: {field, name}

    case repeated do
      [] ->
        :ok

      [{field, name} | _rest] ->
        {:error, Error.new(:invalid_request, "#{field} names #{name} more than once.")}
    end
  end

  defp find_repeated(fields, {field, key}) do
    names =
      fields
      |> Map.get(field, [])
      |> Enum.map(& &1[key])

    names
    |> Kernel.--(Enum.uniq(names))
    |> Enum.uniq()
  end

  defp check_sources(sources, %Config.Rest{options: options}) do
    listed =
      for key <- [:auth, :headers],
          {_place, source} <- Keyword.get(options, key, %{}),
          do: source

    OwnerSources.check(sources, listed)
  end

  defp read_description(daemon, {name, _entry} = saved) do
    rest = Rest.name(daemon.wardrik)

    case Rest.read_saved(rest, saved) do
      :ok ->
        :ok

      {:error, reason} ->
        {:error, Error.new(:invalid_request, "#{name} isn't saved: #{reason}")}
    end
  end

  defp forget_unused(_tools, nil), do: :ok

  defp forget_unused(%SavedTools{operations: %Operations{daemon: daemon}} = tools, previous) do
    wardrik = SavedTools.fetch_wardrik(tools)

    same =
      for %{name: name, fields: fields} = api <- Owned.all(wardrik, __MODULE__),
          {name, fields} == {previous.name, previous.fields},
          do: api

    with [] <- same,
         {:ok, entry} <- read_entry(previous.name, previous.fields) do
      daemon.wardrik
      |> Rest.name()
      |> Rest.forget_saved({previous.name, entry})
    else
      _used -> :ok
    end
  end

  @impl SavedTools
  @doc false
  def noun, do: "API"

  @impl SavedTools
  @doc false
  def list_declared_names(%Operations{daemon: daemon}),
    do: Enum.map(daemon.config.rest, fn {declared, _value} -> declared end)

  defp list_declared(%SavedTools{operations: %Operations{daemon: daemon}} = tools, "deployment") do
    for {name, %Config.Rest{reader: reader, location: location, options: options}} <-
          daemon.config.rest do
      agents = SavedTools.list_agents(tools, name)

      %{
        "owner" => "deployment",
        "name" => name,
        "source" => "config",
        Atom.to_string(reader) => location,
        "base_url" => options[:base_url],
        "agents" => SavedTools.show_agents(tools, agents)
      }
    end
  end

  defp list_declared(_tools, _owner), do: []
end
