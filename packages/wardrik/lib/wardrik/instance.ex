defmodule Wardrik.Instance do
  @moduledoc false

  use GenServer

  @model_settings [:prices, :model_options, :endpoints]

  @doc """
  Starts the process that keeps the running `%Wardrik{}` in `:persistent_term`, under the
  instance's name.

  A process that reads the struct from `:persistent_term` doesn't copy it. Agents read the struct
  several times as they wake and in every turn. If each read copied the struct, each agent would
  hold hundreds of kilobytes of copies until it went idle. The key includes the instance's name, so
  several instances on one node keep apart. The struct leaves `:persistent_term` when the instance
  stops.

  Raises `ArgumentError` if another instance on this node keeps its data in the same store and scope.
  Two such instances would take each other's agents and triggers. Instances on other nodes of a
  cluster share a store on purpose, and have the same name.
  """
  @spec start_link(Wardrik.t()) :: GenServer.on_start()
  def start_link(%Wardrik{name: name} = wardrik) do
    wardrik
    |> find_sharing()
    |> refuse_sharing(name)

    GenServer.start_link(__MODULE__, wardrik, name: process(name))
  end

  defp find_sharing(%Wardrik{name: name, store: store}) do
    place = read_place(store)

    Enum.find_value(:persistent_term.get(), fn
      {{__MODULE__, other}, %Wardrik{store: kept}} when other != name ->
        if read_place(kept) == place and running?(other), do: other

      _another_term ->
        nil
    end)
  end

  defp read_place(%Wardrik.Store{adapter: adapter, config: config, scope: scope}),
    do: {adapter, config, scope}

  defp running?(instance) do
    pid =
      instance
      |> process()
      |> Process.whereis()

    pid != nil
  end

  defp refuse_sharing(nil, _name), do: :ok

  defp refuse_sharing(other, name) do
    raise ArgumentError,
          "#{inspect(name)} can't use the same store as #{inspect(other)}, because each would take " <>
            "the other's agents and triggers. Give each its own scope, such as " <>
            "`store: Wardrik.Store.scope(store, \"support\")`. A scope hides what was stored " <>
            "without it, so leave the store of the one that already has data as it is."
  end

  @doc """
  Replaces the model settings of the running `instance` with those in `settings`. Returns `:changed`,
  or `:unchanged` if the instance had them.
  """
  @spec put_model_settings(atom(), map()) :: :changed | :unchanged
  def put_model_settings(instance, settings) do
    instance
    |> process()
    |> GenServer.call({:put_model_settings, Map.take(settings, @model_settings)})
  end

  @doc """
  Returns `wardrik` with the model settings that its instance runs with now. A process that keeps
  `wardrik` for as long as it runs would otherwise use those the instance started with.
  """
  @spec read_model_settings(Wardrik.t()) :: Wardrik.t()
  def read_model_settings(%Wardrik{name: name} = wardrik) do
    case fetch(name) do
      {:ok, running} -> Map.merge(wardrik, Map.take(running, @model_settings))
      :error -> wardrik
    end
  end

  @impl GenServer
  def init(%Wardrik{name: name} = wardrik) do
    Process.flag(:trap_exit, true)

    name
    |> key()
    |> :persistent_term.put(wardrik)

    {:ok, name}
  end

  @impl GenServer
  def handle_call({:put_model_settings, settings}, _from, name) do
    running = fetch!(name)
    {:reply, replace(running, Map.merge(running, settings)), name}
  end

  defp replace(running, running), do: :unchanged

  defp replace(_running, %Wardrik{name: name} = wardrik) do
    name
    |> key()
    |> :persistent_term.put(wardrik)

    :changed
  end

  @impl GenServer
  def terminate(_reason, name) do
    name
    |> key()
    |> :persistent_term.erase()
  end

  @doc "Returns the running `%Wardrik{}`. Raises `ArgumentError` if it isn't started."
  @spec fetch!(atom() | Wardrik.t()) :: Wardrik.t()
  def fetch!(%Wardrik{} = wardrik), do: wardrik

  def fetch!(instance) when is_atom(instance) do
    instance
    |> key()
    |> :persistent_term.get()
  rescue
    ArgumentError ->
      reraise ArgumentError,
              "#{inspect(instance)} isn't started. Add it to your supervision tree, ahead of what uses it.",
              __STACKTRACE__
  end

  @doc "Returns `{:ok, wardrik}` while `instance` runs, else `:error`."
  @spec fetch(atom()) :: {:ok, Wardrik.t()} | :error
  def fetch(instance) when is_atom(instance) do
    key = key(instance)

    case :persistent_term.get(key, nil) do
      nil -> :error
      wardrik -> {:ok, wardrik}
    end
  end

  defp key(instance), do: {__MODULE__, instance}

  defp process(instance), do: Module.concat(instance, Instance)

  @doc "Returns `instance`'s name."
  @spec name(atom() | Wardrik.t()) :: atom()
  def name(%Wardrik{name: name}), do: name
  def name(instance) when is_atom(instance), do: instance

  @doc "Returns the name of the instance's registry."
  @spec registry(atom()) :: atom()
  def registry(instance), do: Module.concat(instance, Registry)

  @doc "Returns the code `use Wardrik` injects."
  @spec using(atom() | nil) :: Macro.t()
  def using(otp_app), do: {:__block__, [], [start(otp_app), scopes()]}

  defp start(otp_app) do
    quote do
      @behaviour Wardrik

      @doc "Starts Wardrik with `opts` over this module's config. See `Wardrik.start_link/1`."
      @spec start_link(keyword()) :: Supervisor.on_start()
      def start_link(opts \\ []) do
        {:ok, config} = init(Keyword.merge(unquote(app_config(otp_app)), opts))
        Wardrik.start_link([name: __MODULE__] ++ Keyword.delete(config, :name))
      end

      @doc false
      def child_spec(opts),
        do: %{id: __MODULE__, start: {__MODULE__, :start_link, [opts]}, type: :supervisor}

      @impl Wardrik
      def init(config), do: {:ok, config}

      defoverridable init: 1
    end
  end

  defp scopes do
    quote do
      @doc "Returns the scope `principal` acts in. See `Wardrik.as/3`."
      @spec as(Wardrik.Principal.t() | String.t(), keyword()) :: Wardrik.Scope.t()
      def as(principal, opts \\ []), do: Wardrik.as(__MODULE__, principal, opts)
    end
  end

  defp app_config(nil), do: []

  defp app_config(otp_app),
    do: quote(do: Application.get_env(unquote(otp_app), __MODULE__, []))
end
