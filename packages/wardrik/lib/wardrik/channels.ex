defmodule Wardrik.Channels do
  @moduledoc """
  Connects chat apps while your app runs, and lets your customers add your chat app to their own
  workspaces.

  You need this module in two cases. If each customer brings their own Slack app, add it with
  `add/2` when they save it. If your customers add your Slack app to their workspaces, put an "Add
  to Slack" button in your app that sends them to the URL from `install_url/2`.

  For one chat app that you know in advance, use Wardrik's `:channels` option instead: see [Chat
  apps](chat.md).

      # Add a chat app, and remove it
      :ok = Wardrik.Channels.add(MyApp.AgentRuntime, {"support", {WardrikSlack, opts}})
      :ok = Wardrik.Channels.remove(MyApp.AgentRuntime, "support")

      # 1. Send the person to the chat app
      {:ok, url} =
        Wardrik.Channels.install_url(MyApp.AgentRuntime,
          channel: "slack",
          owner: "acme",
          return_to: "/settings"
        )

      # 2. When the chat app sends them back
      {:ok, installation, next} =
        Wardrik.Channels.complete_install(MyApp.AgentRuntime,
          channel: "slack",
          owner: "acme",
          query: params
        )

      # 3. To remove it
      :ok =
        Wardrik.Channels.uninstall(MyApp.AgentRuntime,
          channel: "slack",
          workspace: installation.workspace
        )

      # The workspaces an owner added, for your resolver's `:channels`
      Wardrik.Channels.list_installations(MyApp.AgentRuntime, channel: "slack", owner: "acme")

  `:owner` is whatever your app calls who installs it. The adapter, such as `WardrikSlack`, does
  the work, and returns an error if it can't.

  An added chat app runs on this node only, and only until Wardrik stops. To keep it, keep it
  where your `:added_channels` function reads it, and add it on each node. See `Wardrik.start_link/1`.
  """

  alias Wardrik.Channel.Installation
  alias Wardrik.Channels.Slots

  @arities %{install_url: 2, complete_install: 2, uninstall: 2}

  @doc """
  Starts the chat app given as `{name, {adapter, opts}}` on this node. Returns an error if
  there's a chat app of that name here already, or if it doesn't start.
  """
  @spec add(atom(), {String.t(), {module(), keyword()}}) :: :ok | {:error, String.t()}
  def add(instance, {name, _channel} = channel) do
    wardrik = Wardrik.Instance.fetch!(instance)

    with :error <- Wardrik.Operations.Channels.find(wardrik, name),
         {:ok, _slot} <- Slots.start_child(wardrik, channel) do
      :ok
    else
      {:ok, _channel} -> {:error, "There's a channel #{name} here already."}
      {:error, {:already_started, _slot}} -> {:error, "There's a channel #{name} here already."}
      {:error, why} -> {:error, "The channel #{name} didn't start: #{inspect(why)}"}
    end
  end

  @doc """
  Stops the chat app `name` that `add/2` started on this node. Returns an error if none was added
  by that name: one Wardrik started with stays.
  """
  @spec remove(atom(), String.t()) :: :ok | {:error, String.t()}
  def remove(instance, name) do
    case Slots.stop_child(instance, name) do
      :ok -> :ok
      :error -> {:error, "There's no channel #{name} that was added here."}
    end
  end

  @doc """
  Returns the URL that installs `:channel`'s chat app for `:owner`.

  ## Options

    * `:return_to` - where to send them after.
  """
  @spec install_url(atom(), keyword()) :: {:ok, String.t()} | {:error, String.t()}
  def install_url(instance, args) do
    install = %Wardrik.Chat.Install{
      owner: Keyword.fetch!(args, :owner),
      return_to: args[:return_to]
    }

    adapt(instance, Keyword.fetch!(args, :channel), :install_url, [install])
  end

  @doc """
  Completes an install from its callback `:query`. Returns the installation and where to go next.
  """
  @spec complete_install(atom(), channel: String.t(), owner: String.t(), query: map()) ::
          {:ok, Installation.t(), String.t() | nil} | {:error, String.t()}
  def complete_install(instance, args) do
    install = %Wardrik.Chat.Install{
      owner: Keyword.fetch!(args, :owner),
      query: Keyword.fetch!(args, :query)
    }

    adapt(instance, Keyword.fetch!(args, :channel), :complete_install, [install])
  end

  @doc "Uninstalls `:channel`'s chat app from `:workspace`."
  @spec uninstall(atom(), channel: String.t(), workspace: String.t()) ::
          :ok | {:error, String.t()}
  def uninstall(instance, args),
    do:
      adapt(instance, Keyword.fetch!(args, :channel), :uninstall, [
        Keyword.fetch!(args, :workspace)
      ])

  @doc """
  Returns `:channel`'s installations for `:owner`, or `[]`.
  """
  @spec list_installations(atom(), channel: String.t(), owner: String.t()) :: [Installation.t()]
  def list_installations(instance, args) do
    case fetch(instance, Keyword.fetch!(args, :channel)) do
      {:ok, {adapter, opts}} ->
        channel = Wardrik.Chat.channel(adapter, opts)
        Wardrik.Chat.Channel.list_installations(channel, Keyword.fetch!(args, :owner))

      {:error, _why} ->
        []
    end
  end

  @doc """
  Returns the adapter and options of the channel named `name`, so you can call the adapter's
  callbacks yourself.

      {:ok, {adapter, opts}} = Wardrik.Channels.fetch(MyApp.AgentRuntime, "slack")
      adapter.notify(notification, opts)

  `opts` are the same options Wardrik passes to each `Wardrik.Channel` callback, with secrets
  already decrypted.
  """
  @spec fetch(atom(), String.t()) :: {:ok, {module(), keyword()}} | {:error, String.t()}
  def fetch(instance, name) do
    case Wardrik.Operations.Channels.fetch(instance, name) do
      {:ok, channel} -> {:ok, channel}
      :error -> {:error, "There's no channel #{name} here."}
    end
  end

  defp adapt(instance, name, callback, arguments) do
    with {:ok, {adapter, opts}} <- fetch(instance, name),
         :ok <- supports(adapter, callback, name) do
      apply(adapter, callback, arguments ++ [Wardrik.Chat.channel(adapter, opts)])
    end
  end

  defp supports(adapter, callback, name) do
    Code.ensure_loaded(adapter)

    if function_exported?(adapter, callback, Map.fetch!(@arities, callback)),
      do: :ok,
      else: {:error, "The channel #{name} isn't added to workspaces this way."}
  end
end
