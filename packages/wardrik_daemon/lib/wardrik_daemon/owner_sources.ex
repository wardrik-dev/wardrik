defmodule WardrikDaemon.OwnerSources do
  @moduledoc """
  Checks and binds the sources of secrets that an owner saves with a tool, such as a computer's
  secrets or an API's `auth`.

      sources = WardrikDaemon.OwnerSources.new(wardrik, "acme")
      {:ok, references} = WardrikDaemon.OwnerSources.check(sources, [{:key, "NPM"}, {:credential, "github"}])

    * `{:key, name}` is an API key that the owner holds, sealed for `api_key`. The tool reads it with
      the owner's keys, whoever the agent works for. See `WardrikDaemon.OwnerKeys`.
    * `{:credential, name}` is a token of the person that the agent works for. It names an OAuth app
      that the owner may use, or a credential that the deployment's broker answers.
  """

  alias Wardrik.Credentials.Broker
  alias Wardrik.Error
  alias Wardrik.OAuth.Apps
  alias Wardrik.Principal
  alias WardrikDaemon.OwnerKeys

  @enforce_keys [:wardrik, :owner]
  defstruct [:wardrik, :owner]

  @typedoc "An owner, in the Wardrik that holds its keys and apps."
  @type t() :: %__MODULE__{wardrik: Wardrik.t(), owner: String.t()}

  @typedoc "Where a secret comes from: `{:key, name}` or `{:credential, name}`."
  @type source() :: {:key, String.t()} | {:credential, String.t()}

  @doc "Returns `owner` in `wardrik`."
  @spec new(Wardrik.t(), String.t()) :: t()
  def new(wardrik, owner), do: %__MODULE__{wardrik: wardrik, owner: owner}

  @doc """
  Checks that the owner holds each key that `sources` names, and finds each credential's reference: the
  OAuth app that the owner may use, or the name the broker answers. Returns the references by name.
  """
  @spec check(t(), [source() | String.t()]) ::
          {:ok, %{String.t() => String.t()}} | {:error, Error.t()}
  def check(%__MODULE__{} = sources, listed) do
    with :ok <- check_keys(sources, listed), do: find_references(sources, listed)
  end

  @doc "Returns `sources`, a map of sources, with each key read from the owner's keys."
  @spec give_keys(t(), map()) :: map()
  def give_keys(%__MODULE__{wardrik: wardrik, owner: owner}, sources) do
    keys = {OwnerKeys, wardrik: wardrik.name, owner: owner}
    Map.new(sources, &give_key(&1, keys))
  end

  defp give_key({place, {:key, name}}, keys), do: {place, {:key, name, keys}}
  defp give_key(source, _keys), do: source

  defp check_keys(%__MODULE__{wardrik: wardrik, owner: owner}, listed) do
    vault = Wardrik.vault(wardrik)
    held = for {^owner, name, :api_key} <- Wardrik.Vault.list(vault), do: name

    case for({:key, name} <- listed, name not in held, do: name) do
      [] ->
        :ok

      [name | _rest] ->
        {:error,
         Error.new(:invalid_request, "#{owner} holds no secret #{name} sealed as an api_key.")}
    end
  end

  defp find_references(sources, listed) do
    names = for {:credential, name} <- listed, uniq: true, do: name

    Enum.reduce_while(names, {:ok, %{}}, fn name, {:ok, references} ->
      case find_reference(sources, name) do
        {:ok, reference} -> {:cont, {:ok, Map.put(references, name, reference)}}
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
  end

  defp find_reference(%__MODULE__{wardrik: wardrik} = sources, name) do
    if Broker.answers?(wardrik, name),
      do: {:ok, name},
      else: find_app(sources, name)
  end

  defp find_app(%__MODULE__{wardrik: wardrik, owner: owner}, name) do
    case Apps.choose(wardrik, %Principal{id: owner}, name) do
      %{} = app ->
        {:ok, Apps.reference(app)}

      _none ->
        {:error,
         Error.new(
           :invalid_request,
           "#{owner} has no OAuth app #{name}, and the deployment has no broker that answers it."
         )}
    end
  end
end
