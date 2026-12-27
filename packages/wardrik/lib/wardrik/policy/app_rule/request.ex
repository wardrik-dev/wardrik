defmodule Wardrik.Policy.AppRule.Request do
  @moduledoc """
  What the deployment asks an app rule about a tool call. `to_json/1` gives the protocol's
  `call_decide` body.

    * `:app_rule` - the app rule's name.
    * `:name` and `:arguments` - the tool call.
    * `:labels` - labels of what the run has read, such as `"outside"`.
    * `:origin` - where the call comes from. See `Wardrik.Policy.Origin`.
  """

  alias Wardrik.Policy.Call
  alias Wardrik.Policy.Name
  alias Wardrik.Policy.Origin

  @enforce_keys [:app_rule, :name, :arguments, :labels, :origin]
  defstruct [:app_rule, :name, :arguments, :labels, :origin]

  @type t() :: %__MODULE__{
          app_rule: String.t(),
          name: String.t(),
          arguments: map(),
          labels: [String.t()],
          origin: Origin.t()
        }

  @doc false
  @spec new(String.t(), Call.t()) :: t()
  def new(app_rule, %Call{origin: %Origin{} = origin} = call) do
    %__MODULE__{
      app_rule: app_rule,
      name: call.name,
      arguments: call.arguments,
      labels: call.labels,
      origin: origin
    }
  end

  @doc "Returns the request as the protocol's `call_decide` body."
  @spec to_json(t()) :: map()
  def to_json(%__MODULE__{origin: origin} = request) do
    body = %{
      "app_rule" => request.app_rule,
      "call" => %{
        "id" => origin.call,
        "name" => Name.format_name(request.name),
        "arguments" => request.arguments
      },
      "agent" => origin.agent,
      "conversation" => origin.conversation,
      "run" => origin.run,
      "principal" => encode_principal(origin.principal),
      "labels" => request.labels
    }

    Map.reject(body, fn {_key, value} -> is_nil(value) end)
  end

  defp encode_principal(nil), do: nil
  defp encode_principal(%Wardrik.Principal{id: id}), do: %{"id" => id}

  @doc """
  Reads an app rule's answer, the protocol's `call_decision` body. Returns `{:error, reason}`
  when the answer doesn't read.
  """
  @spec read_decision(term()) :: {:ok, Wardrik.Policy.decision()} | {:error, String.t()}
  def read_decision(%{"effect" => "allow"}), do: {:ok, :allow}

  def read_decision(%{"effect" => effect} = answer) when effect in ["ask", "deny"] do
    message = answer["message"]
    effect = String.to_existing_atom(effect)
    {:ok, {effect, read_message(message, effect)}}
  end

  def read_decision(_answer),
    do: {:error, "its answer has no effect of allow, ask or deny"}

  defp read_message(message, _effect) when is_binary(message) and message != "", do: message
  defp read_message(_message, :ask), do: "Run this call? An app rule asks a person."
  defp read_message(_message, :deny), do: "An app rule refused this call."
end
