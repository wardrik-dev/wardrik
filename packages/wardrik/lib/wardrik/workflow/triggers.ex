defmodule Wardrik.Workflow.Triggers do
  @moduledoc """
  Starts a workflow's runs without a person: on a schedule, or when a service sends a webhook.
  They're the `schedule` and `webhook` keys of the workflow's `on`.

  `Wardrik.Workflow` lists the other keys, and [Run workflows](workflows.md) shows how a person
  starts a run. To ask one agent on a schedule or from a webhook, without a workflow, use
  `Wardrik.Triggers`.

      on:
        schedule:
          - cron: "0 9 * * 1-5"
            timezone: Europe/Paris
        webhook:
          secret: ${GITHUB_WEBHOOK_SECRET}
          verify: hmac
          header: X-Hub-Signature-256
          prefix: sha256=
          when: event.action == 'opened'

  ## Keys

    * `schedule` - a list of times to start a run. Each has `cron`, a cron expression such as
      `"0 9 * * 1-5"` or `"@daily"`, and an optional `timezone` that the expression is read in,
      the deployment's time zone unless set. A scheduled run's `event` is `{schedule: CRON}`.
    * `webhook` - starts a run for each request sent to the workflow's webhook URL that verifies.
      `secret` names the signing secret in the form `${NAME}`. `verify` is `shared` (default),
      `standard` or `hmac`. With `hmac`, the webhook also takes `header` and `prefix`. See
      `Wardrik.Triggers.Trigger`.
      With `when`, an expression on `event`, only requests for which it's true start a run. A
      webhook run's `event` is the request's JSON body, and what its agent steps are asked is labeled
      `outside`.

  Runs that these start take each input's default, so every required input needs a `default`.
  """

  alias Wardrik.Triggers.Trigger
  alias Wardrik.Workflow.Fields

  @prompt "Start a run."
  @webhook_keys ["secret", "verify", "header", "prefix", "when"]

  @doc """
  Reads `schedule` and `webhook` from the fields of `on`. Returns the fields that
  `Wardrik.Triggers.Trigger.decode/2` reads for each trigger, named `schedule-1`, `schedule-2`, ...
  and `webhook`.
  """
  @spec decode(map()) :: {:ok, [map()]} | {:error, String.t()}
  def decode(on) do
    with {:ok, schedules} <- decode_schedules(Map.get(on, "schedule", [])),
         {:ok, webhook} <- decode_webhook(on["webhook"]),
         do: {:ok, schedules ++ webhook}
  end

  @doc "Returns the `event` a run that the trigger `name` starts reads, given what came with it."
  @spec read_event(String.t(), [map()], String.t() | nil) :: term()
  def read_event("webhook", _triggers, body), do: decode_body(body)

  def read_event(name, triggers, _body) do
    %{"every" => cron} = Enum.find(triggers, &(&1["name"] == name))
    %{"schedule" => cron}
  end

  defp decode_body(body) do
    case JSON.decode(body || "") do
      {:ok, event} -> event
      {:error, _reason} -> nil
    end
  end

  defp decode_schedules(schedules) when is_list(schedules) do
    schedules
    |> Enum.with_index(1)
    |> Enum.reduce_while({:ok, []}, fn {schedule, index}, {:ok, decoded} ->
      case decode_schedule(schedule, index) do
        {:ok, fields} -> {:cont, {:ok, [fields | decoded]}}
        {:error, why} -> {:halt, {:error, why}}
      end
    end)
    |> reverse_decoded()
  end

  defp decode_schedules(_schedules),
    do: {:error, "on.schedule is a list, such as [{cron: \"0 9 * * *\"}]"}

  defp reverse_decoded({:ok, decoded}), do: {:ok, Enum.reverse(decoded)}
  defp reverse_decoded(error), do: error

  defp decode_schedule(%{"cron" => cron} = schedule, index) when is_binary(cron) do
    where = "on.schedule[#{index - 1}]"

    fields =
      schedule
      |> Map.take(["timezone"])
      |> Map.merge(%{
        "name" => "schedule-#{index}",
        "every" => cron,
        "prompt" => @prompt,
        "overlap" => "queue"
      })

    with :ok <- Fields.check_keys(schedule, ["cron", "timezone"], where),
         do: check(fields, where)
  end

  defp decode_schedule(_schedule, index),
    do: {:error, "on.schedule[#{index - 1}] has a cron expression, such as cron: \"0 9 * * *\""}

  defp decode_webhook(nil), do: {:ok, []}

  defp decode_webhook(%{} = webhook) do
    fields = %{"name" => "webhook", "webhook" => webhook, "prompt" => @prompt}

    with :ok <- Fields.check_keys(webhook, @webhook_keys, "on.webhook"),
         {:ok, fields} <- check(fields, "on.webhook"),
         do: {:ok, [fields]}
  end

  defp decode_webhook(_webhook),
    do: {:error, "on.webhook is a map with secret, such as secret: ${WEBHOOK_SECRET}"}

  defp check(fields, where) do
    case Trigger.decode(fields) do
      {:ok, _trigger} -> {:ok, fields}
      {:error, why} -> {:error, "#{where}: #{why}"}
    end
  end
end
