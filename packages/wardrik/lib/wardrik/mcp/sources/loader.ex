defmodule Wardrik.MCP.Sources.Loader do
  @moduledoc false

  # Adds the tools that a conversation opened. What it opened is in its messages, so nothing else is
  # kept, and a tool closes once compaction summarizes the call that opened it. A model call without
  # tools, such as one that summarizes, stays without them.

  @behaviour Wardrik.Middleware

  alias Wardrik.Context
  alias Wardrik.MCP.Sources

  @impl Wardrik.Middleware
  def call(%Context{step: step} = context, next, opts) when step in [:turn, :generate] do
    opened = if Sources.offered?(context), do: Sources.list_opened(context.messages), else: []

    context
    |> load(opened, opts)
    |> next.()
  end

  def call(context, next, _opts), do: next.(context)

  defp load(context, [], _opts), do: context

  defp load(context, opened, opts) do
    sources = Sources.list(context, opts)

    tools =
      for {source, names} <- opened,
          key = sources[source],
          tool <- Sources.pick_tools(key, names, opts),
          do: tool

    %{context | tools: Enum.uniq_by(context.tools ++ tools, & &1.name)}
  end
end
