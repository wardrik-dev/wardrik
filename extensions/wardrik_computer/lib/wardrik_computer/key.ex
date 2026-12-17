defmodule WardrikComputer.Key do
  @moduledoc """
  A key that a service needs, such as a Sprites token. The service's options either hold the key or
  name the `Wardrik.Keys` that gives it.

      key = %WardrikComputer.Key{
        name: "MEDIA_TOKEN",
        option: :token,
        when_missing: "Files can't be shared"
      }

      {:ok, token} = WardrikComputer.Key.fetch(key, token: "s3cret")

      acme = %Wardrik.Principal{id: "acme"}
      {:ok, token} = WardrikComputer.Key.fetch(key, keys: {MyApp.Keys, []}, principal: acme)

  A key from `:keys` is looked up on every request, so a new value works at once. `:principal` is who
  the key belongs to. The lookup raises without it, so it never asks for a key on behalf of no one.
  """

  alias Wardrik.Keys
  alias Wardrik.Principal
  alias Wardrik.Reason

  @enforce_keys [:name, :option, :when_missing]
  defstruct @enforce_keys

  @typedoc """
    * `:name` - the key's name in `Wardrik.Keys`.
    * `:option` - the option that can hold the key's value.
    * `:when_missing` - what doesn't work when there's no key, such as `"Files can't be shared"`. It
      starts the message that `explain/2` returns.
  """
  @type t() :: %__MODULE__{name: String.t(), option: atom(), when_missing: String.t()}

  @doc "Returns the key's value from its option, or from `:keys` if the option isn't set."
  @spec fetch(t(), keyword()) :: {:ok, String.t()} | {:error, term()}
  def fetch(%__MODULE__{option: option} = key, opts) do
    case Keyword.fetch(opts, option) do
      {:ok, value} -> {:ok, value}
      :error -> look_up(key, opts)
    end
  end

  @doc "Returns why the key can't be used, for a person or an agent to read."
  @spec explain(t(), term()) :: String.t()
  def explain(%__MODULE__{name: name, when_missing: problem}, :not_found),
    do: "#{problem}, because there's no #{name}. Ask a person to save one. It works at once."

  def explain(%__MODULE__{name: name}, reason),
    do: "#{name} can't be read: #{Reason.message(reason)}"

  defp look_up(%__MODULE__{name: name}, opts) do
    {module, module_opts} = Keyword.fetch!(opts, :keys)
    %Principal{} = principal = Keyword.fetch!(opts, :principal)
    module.fetch(%Keys.Request{name: name, principal: principal}, module_opts)
  end
end
