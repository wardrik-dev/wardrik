defmodule Wardrik.Vault.Lookup do
  @moduledoc false

  alias Wardrik.Principal

  require Logger

  @spec fetch(atom() | Wardrik.t(), keyword()) :: {:ok, binary()} | {:error, term()}
  def fetch(instance, args) do
    {owner, name, opts} = split_owner(args)

    with {:ok, wardrik} <- sealing(instance) do
      vault = Wardrik.vault(wardrik)
      Wardrik.Vault.fetch(vault, principal(owner), name, opts)
    end
  end

  @spec list(atom() | Wardrik.t()) :: [{String.t(), String.t(), Wardrik.Vault.kind()}]
  def list(instance) do
    case sealing(instance) do
      {:ok, wardrik} ->
        wardrik
        |> Wardrik.vault()
        |> Wardrik.Vault.list()

      {:error, :no_keys} ->
        []
    end
  end

  @doc "Returns whether `:owner` holds the secret `:name` sealed as `:kind`. Needs no key."
  @spec holds?(atom() | Wardrik.t(), keyword()) :: boolean()
  def holds?(instance, args) do
    {owner, name, args} = split_owner(args)
    {owner, name, Keyword.fetch!(args, :kind)} in list(instance)
  end

  @doc """
  Returns `opts` with each `{:secret, name}` read from the deployment's secrets, and each
  `{:secret, owner, name}` from the owner's. A secret that isn't held becomes `nil`.
  """
  @spec resolve_secrets(Wardrik.t(), String.t(), keyword() | map()) :: keyword() | map()
  def resolve_secrets(wardrik, what, opts) when is_map(opts),
    do: Map.new(opts, &resolve_pair(wardrik, what, &1))

  def resolve_secrets(wardrik, what, opts) when is_list(opts),
    do: Enum.map(opts, &resolve_pair(wardrik, what, &1))

  defp resolve_pair(wardrik, what, {_key, {:secret, _name}} = pair),
    do: read_pair(wardrik, what, pair)

  defp resolve_pair(wardrik, what, {_key, {:secret, _owner, _name}} = pair),
    do: read_pair(wardrik, what, pair)

  defp resolve_pair(_wardrik, _what, pair), do: pair

  defp read_pair(wardrik, what, {key, ref}) do
    case value(wardrik, ref) do
      {:ok, value} ->
        {key, value}

      {:error, _reason} ->
        Logger.warning("#{what}'s #{key} names the secret #{name(ref)}, which isn't sealed")
        {key, nil}
    end
  end

  defp name({:secret, name}), do: name
  defp name({:secret, _owner, name}), do: name

  @doc """
  Reads one secret: a string as it is, and a `{:secret, ...}` reference from the vault.
  `resolve_secrets/3` reads secrets the same way and logs what goes wrong. This function logs
  nothing, so that the caller can say once what went wrong.
  """
  @spec read(Wardrik.t(), Wardrik.Vault.value()) :: {:ok, String.t() | nil} | {:error, term()}
  def read(_wardrik, value) when is_binary(value), do: {:ok, value}
  def read(wardrik, ref), do: value(wardrik, ref)

  defp value(%Wardrik{vault_keys: []}, _ref), do: {:error, :no_keys}

  defp value(wardrik, ref) do
    wardrik
    |> Wardrik.vault()
    |> Wardrik.Vault.value(ref)
  end

  defp sealing(instance) do
    case Wardrik.Instance.fetch!(instance) do
      %Wardrik{vault_keys: []} -> {:error, :no_keys}
      wardrik -> {:ok, wardrik}
    end
  end

  defp split_owner(args) do
    {owner, args} = Keyword.pop!(args, :owner)
    {name, args} = Keyword.pop!(args, :name)
    {owner, name, args}
  end

  defp principal(owner), do: %Principal{id: owner}
end
