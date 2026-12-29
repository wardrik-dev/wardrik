defmodule Wardrik.Operations.Running do
  @moduledoc """
  Finds the agents operations act on, waking them if needed.

  An agent sleeps when it has nothing to do, and an operation such as `Wardrik.Agent.ask/4` wakes
  it. [Operations](operations.md) introduces operations.
  """

  @behaviour WardrikCore.Configure

  alias Wardrik.Definitions
  alias Wardrik.Error
  alias Wardrik.Reason
  alias Wardrik.Setup
  alias Wardrik.Store.Durable

  @typedoc "An agent's ID and its conversation's, `nil` for the agent's own."
  @type key() :: {String.t(), String.t() | nil}

  @typedoc "An agent's ID, for its own history, or a `t:key/0`."
  @type agent() :: String.t() | key()

  @doc "Returns the key an operation's `input` names."
  @spec key(map()) :: key()
  def key(input), do: {Map.fetch!(input, "agent"), input["conversation"]}

  @doc "Returns the running `agent`, or `nil`."
  @spec whereis(Wardrik.t(), agent()) :: pid() | nil
  def whereis(wardrik, agent) do
    wardrik
    |> Wardrik.agents()
    |> WardrikCore.whereis(agent)
  end

  @doc "Returns `agent`, waking it from its definition if needed, or a `not_found` error."
  @spec ensure_awake(Wardrik.t(), agent()) :: {:ok, pid()} | {:error, Error.t()}
  def ensure_awake(wardrik, agent) when is_binary(agent), do: ensure_awake(wardrik, {agent, nil})

  def ensure_awake(wardrik, key) do
    case whereis(wardrik, key) do
      nil -> wake(wardrik, key)
      pid -> {:ok, pid}
    end
  end

  @doc "Returns whether the agent `key` is running, saved or defined."
  @spec known?(Wardrik.t(), key()) :: boolean()
  def known?(wardrik, {agent, _conversation} = key) do
    agents = Wardrik.agents(wardrik)

    whereis(wardrik, key) != nil or Definitions.fetch(wardrik, agent) != :error or
      key in WardrikCore.list(agents, agent)
  end

  @doc "Returns the keys of the saved agent `agent` and its conversations."
  @spec list_saved_keys(Wardrik.t(), String.t()) :: [key()]
  def list_saved_keys(wardrik, agent) do
    agents = Wardrik.agents(wardrik)
    WardrikCore.list(agents, agent)
  end

  @doc "Returns the agent `agent`'s definition, or a `not_found` error."
  @spec definition(Wardrik.t(), String.t()) :: {:ok, map()} | {:error, Error.t()}
  def definition(wardrik, agent) do
    case Definitions.fetch(wardrik, agent) do
      {:ok, definition} -> {:ok, definition}
      :error -> {:error, Error.new(:not_found, "There's no definition of #{agent}.")}
    end
  end

  @doc """
  Starts the agent `opts` describe, or reconfigures it from its next turn.

  A lookup can still find an agent for a moment after it stopped, for example after it was
  deleted on another node. Such an agent is started again.
  """
  @spec bring(Wardrik.t(), keyword()) :: {:ok, pid()} | {:error, Error.t()}
  def bring(wardrik, opts) do
    opts =
      wardrik
      |> Wardrik.Instance.read_model_settings()
      |> Setup.agent(opts)

    key = {Keyword.fetch!(opts, :agent_id), opts[:conversation]}

    case whereis(wardrik, key) do
      nil -> start(wardrik, key, opts)
      pid -> reconfigure(wardrik, key, pid, opts)
    end
  rescue
    error in ArgumentError -> {:error, Error.new(:invalid_request, Exception.message(error))}
  end

  @doc "Returns `opts` for the agent's conversation `conversation`."
  @spec put_conversation(keyword(), String.t() | nil) :: keyword()
  def put_conversation(opts, nil), do: opts
  def put_conversation(opts, conversation), do: Keyword.put(opts, :conversation, conversation)

  @doc """
  Gives an agent that loads by itself, for example after a crash, its settings from its definition.
  An agent started from code without one waits until it's started again.
  """
  @impl WardrikCore.Configure
  def configure({agent, conversation}, name) do
    wardrik = Wardrik.Instance.fetch!(name)

    with {:ok, definition} <- definition(wardrik, agent),
         {:ok, opts} <- Wardrik.Resolution.resolve(wardrik, agent, definition) do
      opts = Setup.agent(wardrik, put_conversation(opts, conversation))
      {:ok, Keyword.drop(opts, [:agent_id, :conversation])}
    else
      {:error, _reason} -> :none
    end
  end

  defp wake(wardrik, {agent, conversation}) do
    with {:ok, definition} <- definition(wardrik, agent),
         {:ok, opts} <- Wardrik.Resolution.resolve(wardrik, agent, definition),
         do: bring(wardrik, put_conversation(opts, conversation))
  end

  defp start(wardrik, key, opts) do
    agents = Wardrik.agents(wardrik)

    case WardrikCore.start_agent(agents, opts) do
      {:ok, pid} ->
        {:ok, pid}

      {:error, {:already_started, {pid, _meta}}} ->
        configure_started(wardrik, key, pid, opts)

      # Another node started it first, and answered from there.
      {:error, {:already_started, pid}} when is_pid(pid) ->
        configure_started(wardrik, key, pid, opts)

      {:error, {:unreadable, reason}} ->
        unreadable(wardrik, key, reason)

      {:error, :timeout} ->
        busy(key)

      {:error, :not_running} ->
        {:error, Error.new(:unavailable, "#{describe(key)} stopped while it started. Try again.")}

      {:error, reason} ->
        fail_start(key, reason)
    end
  end

  @doc """
  Returns why the saved states of those of `keys` that can't be read can't be, by key, once a read
  found it so. The others are left out.
  """
  @spec list_unreadable(Wardrik.t(), [key()]) :: %{key() => String.t()}
  def list_unreadable(_wardrik, []), do: %{}

  def list_unreadable(wardrik, keys) do
    saved = Map.new(keys, &{save_key(wardrik, &1), &1})
    reasons = Durable.list_unreadable_reasons(wardrik.store, Map.keys(saved))
    Map.new(reasons, fn {saved_key, reason} -> {Map.fetch!(saved, saved_key), reason} end)
  end

  @doc """
  Returns what kind of crash stopped the agent `key` for good, and when, or `:error` if none did.
  Reads the agent's whole saved state, so call it for one agent at a time.
  """
  @spec fetch_crash(Wardrik.t(), key()) ::
          {:ok, %{reason: String.t(), at: DateTime.t() | nil}} | :error
  def fetch_crash(wardrik, key) do
    agents = Wardrik.agents(wardrik)
    WardrikCore.fetch_crash(agents, key)
  end

  @doc """
  Starts over each of the agent `agent`'s saved states that can't be read, its own and its
  conversations'. Returns what was started over, and why.
  """
  @spec reset_unreadable(Wardrik.t(), String.t()) :: [String.t()]
  def reset_unreadable(wardrik, agent) do
    for key <- list_saved_keys(wardrik, agent),
        saved = save_key(wardrik, key),
        {:error, reason} <- [Durable.check(wardrik.store, saved)] do
      :ok = Durable.discard(wardrik.store, saved)
      "#{describe(key)} started over because its saved state couldn't be read: #{reason}."
    end
  end

  defp save_key(wardrik, key) do
    wardrik
    |> Wardrik.agents()
    |> WardrikCore.build_state_key(key)
  end

  defp reconfigure(wardrik, key, pid, opts) do
    case handle_configure(wardrik, key, pid, opts) do
      {:error, :not_running} -> start(wardrik, key, opts)
      result -> result
    end
  end

  defp handle_configure(wardrik, key, pid, opts) do
    case WardrikCore.configure(pid, Keyword.drop(opts, [:agent_id, :conversation])) do
      :ok -> {:ok, pid}
      {:error, :not_running} -> {:error, :not_running}
      {:error, :timeout} -> busy(key)
      {:error, {:unreadable, reason}} -> unreadable(wardrik, key, reason)
    end
  end

  defp busy(key),
    do: {:error, Error.new(:unavailable, "#{describe(key)} is busy starting. Try again.")}

  defp fail_start(key, {%{__struct__: DBConnection.ConnectionError}, _stacktrace}),
    do:
      {:error,
       Error.new(
         :unavailable,
         "#{describe(key)} didn't start because the store is busy. Try again in a moment."
       )}

  defp fail_start(key, reason),
    do:
      {:error,
       Error.new(:unavailable, "#{describe(key)} didn't start: #{Reason.message(reason)}")}

  defp configure_started(wardrik, key, pid, opts) do
    case handle_configure(wardrik, key, pid, opts) do
      {:error, :not_running} ->
        {:error, Error.new(:unavailable, "#{describe(key)} was stopping. Try again.")}

      result ->
        result
    end
  end

  # Noted, so `unreadable/2` answers and defining the agent again starts it over.
  defp unreadable(wardrik, key, reason) do
    :ok = Durable.note(wardrik.store, save_key(wardrik, key), reason)

    {:error,
     Error.new(
       :conflict,
       "#{describe(key)} can't start because its saved state can't be read: #{reason}. Define it again to start it over; its definition, files and events stay."
     )}
  end

  @doc "Describes the agent `key` for people: its ID, and its conversation's."
  @spec describe(key()) :: String.t()
  def describe({agent, nil}), do: agent
  def describe({agent, conversation}), do: "#{agent}'s conversation #{conversation}"
end
