defmodule Wardrik.Today do
  @moduledoc """
  Middleware that tells the agent today's date in its time zone at the start of each turn.

  Wardrik adds it to every agent that you define: see [Define agents](definitions.md).
  `Wardrik.Middleware` describes middleware, for an agent that you start yourself.

      middleware: [{Wardrik.Today, timezone: "America/Los_Angeles"}]

  It adds one line to the turn's instructions, such as "Today is Thursday, December 24, 2026, in
  the America/Los_Angeles time zone (PST)." The line names the day and not the time, so the
  instructions change once a day and the model provider can reuse its cache of the conversation
  between turns.

  ## Options

    * `:timezone` - the agent's IANA time zone. Required.
  """

  @behaviour Wardrik.Middleware

  alias Wardrik.Context

  @impl Wardrik.Middleware
  def call(%Context{step: :turn, instructions: instructions} = context, next, opts) do
    line =
      opts
      |> Keyword.fetch!(:timezone)
      |> describe(DateTime.utc_now())

    case next.(%{context | instructions: add(instructions, line)}) do
      {:ok, context} -> {:ok, %{context | instructions: instructions}}
      {:park, reason, context} -> {:park, reason, %{context | instructions: instructions}}
      {:error, reason} -> {:error, reason}
    end
  end

  def call(context, next, _opts), do: next.(context)

  @doc """
  Returns the line that tells the agent the date at `now` in `timezone`.

      Wardrik.Today.describe("America/Los_Angeles", ~U[2026-12-24 23:00:00Z])
      #=> "Today is Thursday, December 24, 2026, in the America/Los_Angeles time zone (PST)."
  """
  @spec describe(String.t(), DateTime.t()) :: String.t()
  def describe(timezone, now) do
    local = DateTime.shift_zone!(now, timezone, Tz.TimeZoneDatabase)
    date = Calendar.strftime(local, "%A, %B %-d, %Y")
    "Today is #{date}, in the #{timezone} time zone (#{local.zone_abbr})."
  end

  defp add(nil, line), do: line
  defp add(instructions, line), do: instructions <> "\n\n" <> line
end
