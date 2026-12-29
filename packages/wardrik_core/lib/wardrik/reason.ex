defmodule Wardrik.Reason do
  @moduledoc """
  Turns the reason that something failed into a sentence that a person can read. For example,
  `{:error, :econnrefused}` becomes "connection refused".

  Use it when your app shows why a run, a tool or a model call failed. [Events](events.md) shows
  the events that carry these reasons.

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

  Arguments that don't match a tool's schema get the deepest field that failed, and the reasons
  found there:

      "The value at /n is invalid: value is not of type integer."

  So do arguments that a keyword schema's own check refused, such as a `{:custom, ...}` type:

      "The value at /opts/slug is invalid: must be lowercase letters and dashes."

  A model's stream that broke gets the words of the failure that broke it, such as "connection
  refused", not ReqLLM's message, which quotes that failure as an Elixir term.

  To choose the words for a reason of your own, make it an exception, or a struct or map with a
  `message` string.

  An exit from a call to a process that failed, such as a `GenServer.call/3` exit, gets the words of
  why it failed.

  A reason with no words, such as an unknown tuple, gets a general sentence with a key, such as
  `fail_k3m9q2x7v4bn`. The reason itself is logged as a warning with the key, for whoever runs the
  deployment, and sent to `:telemetry` as `[:wardrik, :reason, :unknown]`, with `key` and `reason`
  as its metadata. Wardrik keeps it there for an hour, so whoever was shown the key can read the
  failure: see `Wardrik.Failures`.
  """

  require Logger

  @unknown_event [:wardrik, :reason, :unknown]
  @refused_option ~r/\Ainvalid value for :(\w+) option: (.*?)(?: \(in options \[(.*)\]\))?\z/s

  @doc "Returns the words for `reason`."
  @spec message(term()) :: String.t()
  def message(reason) when is_binary(reason), do: reason

  # ReqLLM's stream error quotes the failure it wraps as an Elixir term. The failure has the words.
  def message(%ReqLLM.Error.API.Stream{cause: cause}) when not is_nil(cause), do: message(cause)

  def message(%ReqLLM.Error.Validation.Error{tag: :json_schema_validation_failed} = error) do
    root = JSV.build!(error.context[:schema])
    {:error, refused} = JSV.validate(error.context[:data], root)
    describe_refusal(refused)
  end

  def message(%ReqLLM.Error.Validation.Error{tag: :parameter_validation, reason: reason} = error)
      when is_binary(reason) do
    case Regex.run(@refused_option, reason, capture: :all_but_first) do
      [key, why] -> describe_option([], key, why)
      [key, why, within] -> describe_option(String.split(within, ", "), key, why)
      nil -> Exception.message(error)
    end
  end

  def message(%{__exception__: true} = exception), do: Exception.message(exception)
  def message(%{message: message}) when is_binary(message), do: message
  def message(%{error: error}) when is_binary(error), do: error
  def message({:error, reason}), do: message(reason)
  def message({:exit, reason}), do: message(reason)
  def message({:shutdown, reason}), do: message(reason)
  def message({reason, {GenServer, :call, args}}) when is_list(args), do: message(reason)

  def message({%{__exception__: true} = exception, stacktrace}) when is_list(stacktrace),
    do: Exception.message(exception)

  def message({:capacity_limit, _reason}),
    do:
      "Every node runs as many agents as its limits allow. Try again once some agents sleep, or " <>
        "raise the limits."

  def message({:already_started, _holder}),
    do: "Another process still holds its name. Try again in a moment."

  def message({:shutdown_call_failed, _reason}),
    do: "It stopped before it could be asked to stop. Try again in a moment."

  def message({:rehome_reservation_lost, _claim}),
    do: "Another node started it again first. Try again in a moment."

  def message({:erpc, _reason}), do: "The other node couldn't be reached. Try again in a moment."

  def message({:badrpc, {:EXIT, _reason}}),
    do: "It crashed on the other node. Try again in a moment."

  def message({:badrpc, _reason}),
    do: "The other node couldn't be reached. Try again in a moment."

  def message({:http, status}) when is_integer(status), do: "HTTP #{status}"

  def message({:http, status, url}) when is_integer(status) and is_binary(url),
    do: "#{url} answered HTTP #{status}"

  def message(reason) when is_atom(reason) and not is_boolean(reason) and not is_nil(reason),
    do: words(reason)

  def message(reason) do
    key = new_key()
    Logger.warning("No words describe this reason (#{key}): #{inspect(reason)}")
    :telemetry.execute(@unknown_event, %{}, %{key: key, reason: reason})
    "It failed for an unknown reason. Its details are kept as #{key} for an hour."
  end

  defp new_key do
    random =
      9
      |> :crypto.strong_rand_bytes()
      |> Base.encode32(case: :lower, padding: false)

    "fail_" <> random
  end

  defp describe_refusal(refused) do
    %{details: units} = JSV.normalize_error(refused)
    leaves = Enum.flat_map(units, &collect_leaves/1)
    {location, _message} = Enum.max_by(leaves, fn {at, _message} -> String.length(at) end)

    reasons =
      leaves
      |> Enum.filter(fn {at, _message} -> at == location end)
      |> Enum.map(fn {_at, message} -> message end)
      |> Enum.uniq()
      |> Enum.join(", or ")

    path = String.trim_leading(location, "#")
    describe_place(path) <> " is invalid: #{reasons}."
  end

  defp collect_leaves(%{errors: errors, instanceLocation: location}),
    do: Enum.flat_map(errors, &collect_leaves(&1, location))

  defp collect_leaves(%{details: [_ | _] = units}, _location),
    do: Enum.flat_map(units, &collect_leaves/1)

  defp collect_leaves(%{message: message}, location), do: [{location, message}]

  defp describe_option(within, key, why) do
    path =
      within
      |> Enum.map(&String.trim_leading(&1, ":"))
      |> Kernel.++([key])
      |> Enum.join("/")

    "The value at /#{path} is invalid: #{String.trim_trailing(why, ".")}."
  end

  defp describe_place(""), do: "The value"
  defp describe_place(path), do: "The value at #{path}"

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
