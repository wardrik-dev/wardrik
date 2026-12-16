defmodule Wardrik.Reason do
  @moduledoc """
  Puts why something failed into plain words.

  Wardrik shows a failure's reason to people, and to models: in a tool's answer, or when an agent
  it asked couldn't answer. `message/1` gives the words for a reason, so neither sees an Elixir
  term printed as text.

      iex> Wardrik.Reason.message("The file is too large.")
      "The file is too large."

      iex> Wardrik.Reason.message(%ArgumentError{message: "bad input"})
      "bad input"

      iex> Wardrik.Reason.message({:error, :econnrefused})
      "connection refused"

      iex> Wardrik.Reason.message(:not_found)
      "not found"

      iex> Wardrik.Reason.message({:capacity_limit, :no_available_nodes})
      "Every node runs as many agents as its limits allow. Try again once some agents sleep, or raise the limits."

  A model's stream that broke gets the words of the failure that broke it, such as "connection
  refused", not ReqLLM's message, which quotes that failure as an Elixir term.

  To choose the words for a reason of your own, make it an exception, or a struct or map with a
  `message` string.

  A reason with no words, such as a tuple Wardrik doesn't know, gets a general sentence. The
  reason itself is logged, as a warning, for whoever runs Wardrik.
  """

  require Logger

  @unknown "It failed for a reason Wardrik has no words for. The log has the details."

  @doc "Returns the words for `reason`."
  @spec message(term()) :: String.t()
  def message(reason) when is_binary(reason), do: reason

  # ReqLLM's stream error quotes the failure it wraps as an Elixir term. The failure has the words.
  def message(%ReqLLM.Error.API.Stream{cause: cause}) when not is_nil(cause), do: message(cause)

  def message(%{__exception__: true} = exception), do: Exception.message(exception)
  def message(%{message: message}) when is_binary(message), do: message
  def message(%{error: error}) when is_binary(error), do: error
  def message({:error, reason}), do: message(reason)
  def message({:exit, reason}), do: message(reason)
  def message({:shutdown, reason}), do: message(reason)

  def message({%{__exception__: true} = exception, stacktrace}) when is_list(stacktrace),
    do: Exception.message(exception)

  def message({:capacity_limit, _reason}),
    do:
      "Every node runs as many agents as its limits allow. Try again once some agents sleep, or " <>
        "raise the limits."

  def message({:http, status}) when is_integer(status), do: "HTTP #{status}"

  def message({:http, status, url}) when is_integer(status) and is_binary(url),
    do: "#{url} answered HTTP #{status}"

  def message(reason) when is_atom(reason) and not is_boolean(reason) and not is_nil(reason),
    do: words(reason)

  def message(reason) do
    Logger.warning("Wardrik has no words for this reason: #{inspect(reason)}")
    @unknown
  end

  # :inet.format_error/1 knows the words for POSIX and DNS errors, such as :econnrefused.
  defp words(atom) do
    text =
      atom
      |> :inet.format_error()
      |> List.to_string()

    if String.starts_with?(text, "unknown POSIX error"), do: humanize(atom), else: text
  end

  defp humanize(atom) do
    atom
    |> Atom.to_string()
    |> String.replace("_", " ")
  end
end
