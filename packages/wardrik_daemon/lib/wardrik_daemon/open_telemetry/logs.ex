defmodule WardrikDaemon.OpenTelemetry.Logs do
  @moduledoc """
  Exports the daemon's logs over OTLP.

  Every log line at the logger's level or above is exported, with its metadata as attributes. A
  crash report, such as a process that raised, also gets OpenTelemetry's exception attributes, so
  a backend can group crashes by their cause:

    * `exception.type` - the exception's module, such as `RuntimeError`, or `throw` or `exit`.
    * `exception.message` - the exception's message, or the value thrown, or the exit reason.
    * `exception.stacktrace` - the stack trace, formatted as Elixir prints it.
  """

  @handler :otel_logs

  @doc """
  Adds the logger handler that exports logs.

  The handler reads its exporter from the top level of its handler config, a key that the type
  of `:logger.add_handler/3` doesn't list, so Dialyzer doesn't check this function.
  """
  @dialyzer {:nowarn_function, attach: 0}
  @spec attach() :: :ok
  def attach do
    :ok =
      :logger.add_handler(@handler, :otel_log_handler, %{
        exporter: {:otel_exporter_logs_otlp, %{}},
        filters: [exception: {&__MODULE__.add_exception/2, []}]
      })
  end

  @doc "Removes the logger handler that exports logs."
  @spec detach() :: :ok | {:error, term()}
  def detach, do: :logger.remove_handler(@handler)

  @doc """
  Adds the exception attributes to a log event that reports a crash, and drops the raw
  `crash_reason`. Leaves other log events as they are.
  """
  @spec add_exception(:logger.log_event(), term()) :: :logger.log_event()
  def add_exception(%{meta: %{crash_reason: {reason, stacktrace}} = meta} = event, _extra)
      when is_list(stacktrace) do
    attributes = describe(reason, stacktrace)

    meta =
      meta
      |> Map.delete(:crash_reason)
      |> Map.merge(attributes)

    %{event | meta: meta}
  end

  def add_exception(event, _extra), do: event

  defp describe(reason, stacktrace) do
    {type, message} = name_reason(reason)

    %{
      "exception.type": type,
      "exception.message": message,
      "exception.stacktrace": Exception.format_stacktrace(stacktrace)
    }
  end

  defp name_reason({:nocatch, value}), do: {"throw", inspect(value)}

  defp name_reason(%{__exception__: true, __struct__: module} = exception),
    do: {inspect(module), Exception.message(exception)}

  defp name_reason(reason), do: {"exit", Exception.format_exit(reason)}
end
