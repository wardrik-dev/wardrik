defmodule WardrikComputer.Key do
  @moduledoc """
  A key that a service needs, such as a Sprites token. The service's options either hold the key or
  name the `Wardrik.Keys` that gives it.

      key = %WardrikComputer.Key{
        name: "MEDIA_TOKEN",
        option: :token,
        without: "Files can't be shared"
      }

      {:ok, token} = WardrikComputer.Key.fetch(key, token: "s3cret")
      {:ok, token} = WardrikComputer.Key.fetch(key, keys: {MyApp.Keys, []})

  A key from `:keys` is looked up on every request, for no principal, so a new value works at once.
  """

  alias Wardrik.Keys
  alias Wardrik.Reason

  @enforce_keys [:name, :option, :without]
  defstruct @enforce_keys

  @typedoc """
  The key's name in `Wardrik.Keys`, the option that can hold its value, and what a person reads that
  they can't do without it.
  """
  @type t() :: %__MODULE__{name: String.t(), option: atom(), without: String.t()}

  @doc "Returns the key's value from its option, or from `:keys` if the option isn't set."
  @spec fetch(t(), keyword()) :: {:ok, String.t()} | {:error, term()}
  def fetch(%__MODULE__{option: option} = key, opts) do
    case Keyword.fetch(opts, option) do
      {:ok, value} -> {:ok, value}
      :error -> look_up(key, Keyword.fetch!(opts, :keys))
    end
  end

  @doc "Returns why the key can't be used, for a person or an agent to read."
  @spec explain(t(), term()) :: String.t()
  def explain(%__MODULE__{name: name, without: without}, :not_found),
    do: "#{without}, because there's no #{name}. Ask a person to save one. It works at once."

  def explain(%__MODULE__{name: name}, reason),
    do: "#{name} can't be read: #{Reason.message(reason)}"

  defp look_up(%__MODULE__{name: name}, {module, opts}),
    do: module.fetch(%Keys.Request{name: name, principal: nil}, opts)
end
