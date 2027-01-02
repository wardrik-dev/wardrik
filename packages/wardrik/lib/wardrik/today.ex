defmodule Wardrik.Today do
  @moduledoc """
  Middleware that tells the agent today's date in its time zone at the start of each turn.

  Wardrik adds it to every agent that you define: see [Define agents](definitions.md).
  `Wardrik.Middleware` describes middleware, for an agent that you start yourself.

      middleware: [{Wardrik.Today, timezone: "America/Los_Angeles"}]

  It shows one line with the newest message, such as "Today is Thursday, December 24, 2026, in the
  America/Los_Angeles time zone (PST)." The line names the day and not the time, so the agent sees it
  once a day. See `Wardrik.Context.put_note/3`.

  ## Options

    * `:timezone` - the agent's IANA time zone. Required.
  """

  @behaviour Wardrik.Middleware

  alias Wardrik.Context

  @impl Wardrik.Middleware
  def call(%Context{step: :turn} = context, next, opts) do
    line =
      opts
      |> Keyword.fetch!(:timezone)
      |> describe(DateTime.utc_now())

    context
    |> Context.put_note("today", line)
    |> next.()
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
end
