defmodule Wardrik.Policy.AppRule.Nobody do
  @moduledoc """
  Answers no app rule. A policy's app rules use it until the deployment that holds the policy
  answers them, so a policy held outside a deployment applies each app rule's `on_failure`.
  """

  @behaviour Wardrik.Policy.AppRule

  @impl Wardrik.Policy.AppRule
  def decide(_request, _opts), do: {:error, "nothing answers app rules here"}
end
