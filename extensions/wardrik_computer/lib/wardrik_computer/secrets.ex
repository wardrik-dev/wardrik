defmodule WardrikComputer.Secrets do
  @moduledoc false

  alias Wardrik.Context
  alias Wardrik.Credentials
  alias Wardrik.Credentials.Authorization
  alias Wardrik.Keys
  alias Wardrik.Reason
  alias WardrikComputer.Job
  alias WardrikComputer.Output
  alias WardrikComputer.Template

  @type values() :: %{String.t() => String.t()}

  @doc "Fetches each secret, or returns the first that needs a sign-in or can't be fetched."
  @spec fetch(Context.t(), %{String.t() => Template.source()}) ::
          {:ok, values()} | {:park, Authorization.t()} | {:error, String.t()}
  def fetch(context, sources) do
    Enum.reduce_while(sources, {:ok, %{}}, fn {name, source}, {:ok, values} ->
      case fetch_source(context, source) do
        {:ok, value} when is_binary(value) -> {:cont, {:ok, Map.put(values, name, value)}}
        {:ok, _endpoint} -> {:halt, {:error, "#{name} has no token to give the command."}}
        {:error, reason} -> {:halt, {:error, describe_missing(name, source, reason)}}
        {:park, authorization} -> {:halt, {:park, authorization}}
      end
    end)
  end

  @doc "Replaces each secret's value in what the command wrote with its name."
  @spec hide(Job.outcome(), values()) :: Job.outcome()
  def hide({:finished, %Output{text: text} = output}, secrets),
    do: {:finished, %{output | text: replace(text, secrets)}}

  def hide({ending, text}, secrets), do: {ending, replace(text, secrets)}

  defp fetch_source(context, {:credential, name}), do: Credentials.fetch(context, name)
  defp fetch_source(context, {:key, name}), do: Keys.fetch(context, name)

  defp fetch_source(context, {:key, name, keys}),
    do: Keys.fetch(%{context | keys: keys}, name)

  defp describe_missing(name, {:key, key}, :not_found), do: describe_unset(name, key)
  defp describe_missing(name, {:key, key, _keys}, :not_found), do: describe_unset(name, key)

  defp describe_missing(name, _source, reason),
    do: "The command needs #{name}, which can't be fetched: #{Reason.message(reason)}"

  defp describe_unset(name, key),
    do: "The command needs #{name}, and no key named #{key} is set."

  defp replace(text, secrets) do
    for {name, value} <- secrets, value != "", reduce: text do
      text -> String.replace(text, value, "[#{name}]")
    end
  end
end
