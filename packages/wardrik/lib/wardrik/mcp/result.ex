defmodule Wardrik.MCP.Result do
  @moduledoc false

  alias Anubis.MCP.Error
  alias Anubis.MCP.Response
  alias Wardrik.Reason

  @spec answer({:ok, Response.t()} | {:error, term()}) :: {:ok, term()} | {:error, String.t()}
  def answer({:ok, %Response{is_error: true, result: result}}), do: {:error, text(result)}

  def answer({:ok, %Response{result: %{"structuredContent" => structured}}})
      when is_map(structured),
      do: {:ok, structured}

  def answer({:ok, %Response{result: result}}), do: {:ok, text(result)}

  def answer({:error, reason}), do: {:error, describe(reason)}

  @doc "Returns the words for why a server failed: an MCP error's own, else `Wardrik.Reason`'s."
  @spec describe(term()) :: String.t()
  def describe(%Error{} = error), do: message(error)
  def describe(reason), do: Reason.message(reason)

  @doc "Returns the error's message, with the server's answer for an HTTP error."
  @spec message(Error.t()) :: String.t()
  def message(%Error{message: message, data: %{original_reason: {:http_error, status, body}}}),
    do: "#{message}: HTTP #{status}: #{say(body)}"

  def message(%Error{message: message, data: %{original_reason: reason}}),
    do: "#{message}: #{Reason.message(reason)}"

  def message(%Error{message: message}), do: message

  @doc "Returns whether `error` is transient. A 4xx HTTP error isn't."
  @spec passing?(Error.t()) :: boolean()
  def passing?(%Error{data: %{original_reason: {:http_error, status, _body}}}),
    do: status not in 400..499

  def passing?(%Error{}), do: true

  defp say(body) when is_binary(body) do
    case JSON.decode(body) do
      {:ok, %{"error" => %{"message" => message}}} when is_binary(message) -> message
      _other -> body
    end
  end

  defp say(body), do: JSON.encode!(body)

  defp text(result) do
    result
    |> Map.get("content", [])
    |> Enum.map_join("\n", &part/1)
  end

  defp part(%{"type" => "text", "text" => text}), do: text
  defp part(%{"type" => "resource", "resource" => %{"text" => text}}), do: text
  defp part(%{"type" => type}), do: "[A part of type #{type} isn't shown here.]"
end
