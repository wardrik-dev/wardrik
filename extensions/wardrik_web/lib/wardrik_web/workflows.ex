defmodule WardrikWeb.Workflows do
  @moduledoc """
  Turns on the Workflows page, where people write, run and follow workflows: jobs of agent steps
  and commands that run in a fixed order.

  The page edits each workflow as YAML, in the same form as a workflow file, and checks it as you
  type. It saves and runs through Wardrik's `workflows.*` operations, and shows each run's jobs,
  steps and logs as they happen. A workflow in Wardrik's `:workflows` option can't be changed on
  the page, but you can save an edited copy under a new name.

  The assistant beside the page sees the open workflow, its unsaved edits and the open run, so it
  can explain them. When it calls `workflows_put`, the operation's tool, the editor shows its
  workflow, and the person's Save lets the call go ahead.

  The page needs one thing from your app: the owners that the signed-in person may choose from,
  such as their orgs. Implement this behaviour, then turn the page on in the router:

      wardrik_dashboard "/wardrik",
        resolver: {MyAppWeb.WardrikResolver, []},
        settings: [workflows: {MyApp.WardrikWorkflows, []}]

  Include `"deployment"` in the owners to show the workflows in Wardrik's `:workflows` option.
  """

  @typedoc "Your options, as given in the router."
  @type opts() :: term()

  @doc "Returns the owners whose workflows the person may see, in the order the page lists them."
  @callback owners(Wardrik.Scope.t(), opts()) :: [String.t()]
end
