defmodule Wardrik.Operations.NotifyTargets do
  @moduledoc false

  # The targets owners keep for their agents' notices, as the module that sends to each and its
  # options: a webhook is a `Wardrik.Notify.OwnedWebhook`, and a room a `Wardrik.Notify.OwnedRoom`.
  # The deployment's are those Wardrik's `:notify` names. Your resolver gives each agent the
  # targets it routes to; routing to another owner's is `notify_target.use`.

  @behaviour Wardrik.Owned
  @behaviour Wardrik.Format

  alias Wardrik.Error
  alias Wardrik.Notify.OwnedRoom
  alias Wardrik.Notify.OwnedWebhook
  alias Wardrik.Notify.Target
  alias Wardrik.Operations.Changes
  alias Wardrik.Operations.Channels
  alias Wardrik.Owned
  alias Wardrik.Principal
  alias Wardrik.Scope

  @use {"notify_target.use", :notify_target}

  @impl Wardrik.Owned
  def kind, do: "notify_targets"

  @impl Wardrik.Format
  def version, do: 2

  @impl Wardrik.Format
  def dump(%Target{owner: owner, name: name, sender: {OwnedWebhook, opts}}),
    do: %{"owner" => owner, "name" => name, "url" => opts[:url], "secret" => opts[:secret]}

  def dump(%Target{owner: owner, name: name, sender: {OwnedRoom, opts}}),
    do: %{"owner" => owner, "name" => name, "channel" => opts[:channel], "room" => opts[:room]}

  @impl Wardrik.Format
  def load(1, webhook), do: load(2, webhook)

  def load(2, %{"owner" => owner, "name" => name, "channel" => channel, "room" => room}),
    do:
      {:ok,
       %Target{
         owner: owner,
         name: name,
         sender: {OwnedRoom, channel: channel, room: room, owner: owner}
       }}

  def load(2, %{"owner" => owner, "name" => name, "url" => url, "secret" => secret}),
    do: {:ok, %Target{owner: owner, name: name, sender: build_webhook(owner, url, secret)}}

  @doc "Lists the owner's targets. The deployment's include those Wardrik's `:notify` names."
  @spec list(Scope.t(), map()) :: {:ok, map()}
  def list(%Scope{wardrik: wardrik}, %{"owner" => owner}) do
    declared = if owner == Owned.deployment(), do: declare(wardrik), else: []
    owned = Owned.own(wardrik, __MODULE__, owner)
    {:ok, %{"targets" => declared ++ Enum.map(owned, &handle_list/1)}}
  end

  @doc """
  Adds a webhook or a channel's room for the owner's agents' notices, or replaces the owner's
  target with the same name.
  """
  @spec put(Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def put(%Scope{wardrik: wardrik} = scope, %{"owner" => owner, "name" => name} = input) do
    with :ok <- check_undeclared(wardrik, owner, name),
         {:ok, sender} <- read_sender(wardrik, owner, input),
         target = %Target{owner: owner, name: name, sender: sender},
         :ok <- Owned.put(wardrik, __MODULE__, target) do
      place = Map.take(input, ["url", "channel", "room"])
      change(scope, "notify_target.added", {owner, name, place})
      {:ok, handle_list(target)}
    end
  end

  defp read_sender(wardrik, owner, %{"channel" => channel, "room" => room}) do
    case Channels.find(wardrik, channel) do
      {:ok, _channel} ->
        {:ok, {OwnedRoom, channel: channel, room: room, owner: owner}}

      :error ->
        {:error, Error.new(:invalid_request, "There's no channel #{channel} here.")}
    end
  end

  defp read_sender(wardrik, owner, %{"url" => url} = input) do
    with :ok <- reachable(wardrik, url),
         {:ok, secret} <- secret(wardrik, owner, input["secret"]),
         do: {:ok, build_webhook(owner, url, secret)}
  end

  defp build_webhook(owner, url, nil), do: {OwnedWebhook, url: url, owner: owner}

  defp build_webhook(owner, url, secret),
    do: {OwnedWebhook, url: url, owner: owner, secret: secret}

  @doc "Removes one of the owner's own targets. Returns it as it was."
  @spec remove(Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def remove(%Scope{wardrik: wardrik} = scope, %{"owner" => owner, "name" => name}) do
    case Owned.get(wardrik, __MODULE__, Owned.reference(owner, name)) do
      nil ->
        not_removed(wardrik, owner, name)

      target ->
        :ok = Owned.delete(wardrik, __MODULE__, owner, name)
        change(scope, "notify_target.removed", {owner, name, %{}})
        {:ok, handle_list(target)}
    end
  end

  @doc """
  Returns the targets `principal`'s agents route to, by name, with the shape of
  `Wardrik.Resolved`'s `:notify`: its own of each name, else the one another owner lets it
  use, else the deployment's. A name more than one other owner's would do for is left out.
  """
  @spec list_reached(Wardrik.t(), Principal.t()) :: %{
          String.t() => Wardrik.Resolved.notify_target()
        }
  def list_reached(wardrik, principal) do
    candidates =
      Owned.all(wardrik, __MODULE__) ++
        for {name, _target} <- wardrik.notify.targets,
            do: %Target{owner: Owned.deployment(), name: name, sender: name}

    for {name, named} <- Enum.group_by(candidates, & &1.name),
        %Target{sender: sender} <- [Owned.choose(wardrik, principal, named, @use)],
        into: %{},
        do: {name, sender}
  end

  @doc "Returns who keeps the resolved target `target`: its owner, or the deployment."
  @spec owner(Wardrik.Resolved.notify_target()) :: String.t()
  def owner({OwnedWebhook, opts}), do: Keyword.fetch!(opts, :owner)
  def owner({OwnedRoom, opts}), do: Keyword.fetch!(opts, :owner)
  def owner(_target), do: Owned.deployment()

  defp declare(wardrik) do
    for {name, {module, opts}} <- wardrik.notify.targets do
      kind =
        module
        |> Module.split()
        |> List.last()
        |> Macro.underscore()

      target = %{
        "owner" => Owned.deployment(),
        "name" => name,
        "source" => "config",
        "kind" => kind
      }

      if module == Wardrik.Notify.Webhook, do: Map.put(target, "url", opts[:url]), else: target
    end
  end

  defp check_undeclared(wardrik, owner, name) do
    if declared?(wardrik, owner, name),
      do:
        {:error,
         Error.new(
           :conflict,
           "#{name} is a notify target that the deployment's configuration declares."
         )},
      else: :ok
  end

  defp not_removed(wardrik, owner, name) do
    if declared?(wardrik, owner, name),
      do:
        {:error,
         Error.new(
           :invalid_request,
           "#{name} is a notify target that the deployment's configuration declares."
         )},
      else: {:error, Error.new(:not_found, "#{owner} has no notify target #{name}.")}
  end

  defp declared?(wardrik, owner, name),
    do: owner == Owned.deployment() and Map.has_key?(wardrik.notify.targets, name)

  defp reachable(wardrik, url) do
    case wardrik.egress.(url) do
      :ok ->
        :ok

      {:error, why} ->
        {:error, Error.new(:invalid_request, "The target can't be reached: #{why}.")}
    end
  end

  defp secret(_wardrik, _owner, nil), do: {:ok, nil}

  defp secret(wardrik, owner, %{"name" => name}) do
    vault = Wardrik.vault(wardrik)

    if {owner, name, :signing_secret} in Wardrik.Vault.list(vault),
      do: {:ok, name},
      else:
        {:error,
         Error.new(
           :invalid_request,
           "#{owner} holds no secret #{name} sealed as a signing_secret."
         )}
  end

  defp handle_list(%Target{owner: owner, name: name, sender: sender}) do
    Map.merge(
      %{"owner" => owner, "name" => name, "source" => "runtime"},
      describe_sender(sender)
    )
  end

  defp describe_sender({OwnedRoom, opts}),
    do: %{"kind" => "room", "channel" => opts[:channel], "room" => opts[:room]}

  defp describe_sender({OwnedWebhook, opts}) do
    webhook = %{"kind" => "webhook", "url" => opts[:url]}
    if opts[:secret], do: Map.put(webhook, "secret", %{"name" => opts[:secret]}), else: webhook
  end

  defp change(scope, type, {owner, name, data}),
    do:
      Changes.record_deployment(scope,
        type: type,
        subject: "notify_targets/" <> name,
        data: %{"notify_target" => Map.put(data, "name", name), "owner" => owner}
      )
end
