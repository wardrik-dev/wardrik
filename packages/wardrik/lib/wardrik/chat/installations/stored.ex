defmodule Wardrik.Chat.Installations.Stored do
  @moduledoc """
  Keeps installations in Wardrik, for one app added to many workspaces.

  An installation is one workspace that added your chat app, with the token that the workspace
  gave. `Wardrik.Channels` adds them from your app's pages, and [Chat apps](chat.md) introduces
  chat apps. For one workspace, `Wardrik.Chat.Installations.Token` is enough.

      slack: {WardrikSlack, installations: :stored, ...}

  Tokens are sealed in Wardrik's vault, so Wardrik needs `:vault_keys`. Without them, saving fails
  and no installation is found.
  """

  @behaviour Wardrik.Channel.Installations

  alias Wardrik.Channel.Installation
  alias Wardrik.Channel.Installations.Request
  alias Wardrik.Principal
  alias Wardrik.Reason
  alias Wardrik.Vault.Secret

  @impl Wardrik.Channel.Installations
  def fetch(%Request{channel: channel, workspace: workspace} = request, config) do
    store = store(config)

    case Wardrik.Store.get(store, key(channel, workspace)) do
      %{"owner" => owner} -> open(%{request | owner: owner}, config)
      nil -> :error
    end
  end

  defp open(%Request{channel: channel, workspace: workspace, owner: owner}, config) do
    case handle_seal(config, owner, secret(channel, workspace)) do
      {:ok, token} ->
        {:ok, %Installation{channel: channel, workspace: workspace, owner: owner, token: token}}

      {:error, _reason} ->
        :error
    end
  end

  @impl Wardrik.Channel.Installations
  def list_installations(%Request{channel: channel, owner: owner} = request, config) do
    prefix = key(channel, "")
    store = store(config)

    for {key, %{"owner" => ^owner}, _vsn} <- Wardrik.Store.entries(store, prefix),
        workspace = String.replace_prefix(key, prefix, ""),
        {:ok, installation} <- [open(%{request | workspace: workspace}, config)],
        do: installation
  end

  @impl Wardrik.Channel.Installations
  def put(
        %Installation{channel: channel, workspace: workspace, owner: owner} = installation,
        config
      ) do
    kept = %{"owner" => owner}

    with {:ok, _sealed} <- seal(config, owner, secret(channel, workspace), installation.token),
         store = store(config),
         {:ok, _vsn} <- Wardrik.Store.put(store, key(channel, workspace), kept) do
      :ok
    else
      {:error, reason} ->
        {:error, "#{channel} wasn't kept for #{workspace}: #{Reason.message(reason)}"}
    end
  end

  @impl Wardrik.Channel.Installations
  def delete(%Request{channel: channel, workspace: workspace}, config) do
    store = store(config)

    case Wardrik.Store.get(store, key(channel, workspace)) do
      %{"owner" => owner} ->
        :ok = unseal(config, owner, secret(channel, workspace))
        Wardrik.Store.delete(store, key(channel, workspace))

      nil ->
        :ok
    end
  end

  @doc """
  Returns the channel and workspace of each installation that `owner` holds in Wardrik's store
  `store`, in `{channel, workspace}` pairs.
  """
  @spec list_owned(Wardrik.Store.t(), String.t()) :: [{String.t(), String.t()}]
  def list_owned(store, owner) do
    scoped = scope_store(store)

    for {key, %{"owner" => ^owner}, _vsn} <- Wardrik.Store.entries(scoped, "installations/"),
        do: split_key(key)
  end

  defp split_key("installations/" <> key) do
    [channel, workspace] = String.split(key, "/", parts: 2)
    {channel, workspace}
  end

  @doc """
  Deletes the installation of `channel` in `workspace` from Wardrik's store `store`. Its token stays
  in the vault, under its owner.
  """
  @spec delete_owned(Wardrik.Store.t(), {String.t(), String.t()}) :: :ok | {:error, term()}
  def delete_owned(store, {channel, workspace}) do
    store
    |> scope_store()
    |> Wardrik.Store.delete(key(channel, workspace))
  end

  defp scope_store(store), do: Wardrik.Store.scope(store, "wardrik_channel")

  defp handle_seal(config, owner, name) do
    config
    |> vault()
    |> handle_seal_in(owner, name)
  end

  defp handle_seal_in(nil, _owner, _name), do: {:error, :no_keys}

  defp handle_seal_in(vault, owner, name),
    do: Wardrik.Vault.fetch(vault, %Principal{id: owner}, name, kind: :token)

  defp seal(config, owner, name, token) do
    config
    |> vault()
    |> seal_in(owner, name, token)
  end

  defp seal_in(nil, _owner, _name, _token), do: {:error, :no_keys}

  defp seal_in(vault, owner, name, token) do
    secret = %Secret{principal: %Principal{id: owner}, name: name, value: token}
    Wardrik.Vault.put(vault, secret, kind: :token)
  end

  defp unseal(config, owner, name) do
    config
    |> vault()
    |> unseal_in(owner, name)
  end

  defp unseal_in(nil, _owner, _name), do: :ok
  defp unseal_in(vault, owner, name), do: Wardrik.Vault.delete(vault, %Principal{id: owner}, name)

  defp vault(config), do: Keyword.get(config, :vault)

  defp store(config), do: Keyword.fetch!(config, :store)
  defp key(channel, workspace), do: "installations/#{channel}/#{workspace}"
  defp secret(channel, workspace), do: "#{channel}:#{workspace}"
end
