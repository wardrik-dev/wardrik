defmodule Wardrik.DeploymentActivity do
  @moduledoc """
  What the deployment is doing: whether an agent is `busy`, `since` when what the agents do last
  changed, and when work is next due, `next_at`.

  `Wardrik.Deployment.activity/1` returns it. [Run
  Wardrik](https://hexdocs.pm/wardrik/running-wardrik.html) introduces deployments.
  """

  use Wardrik.Type,
    schema: ["deployment_activity"],
    fields: [
      busy: "busy",
      since: {"since", :datetime},
      next_at: {"next_at", :datetime}
    ]
end
