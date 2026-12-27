defmodule Wardrik.AppRules do
  @moduledoc """
  Answers the app rules of the policies a Wardrik holds agents to. See `Wardrik.Policy.AppRule`.

    1. If the deployment's broker lists the app rule in its `app_rules`, the broker answers it.
       See `Wardrik.Credentials.Broker`.
    2. Otherwise a tool worker that lists the app rule answers it. See `Wardrik.Workers`.

  Wardrik gives each policy's app rules `{Wardrik.AppRules, wardrik: name}` when it starts an
  agent.
  """

  @behaviour Wardrik.Policy.AppRule

  alias Wardrik.Credentials.Broker

  @impl Wardrik.Policy.AppRule
  def decide(request, opts) do
    wardrik =
      opts
      |> Keyword.fetch!(:wardrik)
      |> Wardrik.Instance.fetch!()

    module = choose(Broker.answers_app_rule?(wardrik, request.app_rule))
    module.decide(request, opts)
  end

  defp choose(true), do: Broker
  defp choose(false), do: Wardrik.Workers
end
