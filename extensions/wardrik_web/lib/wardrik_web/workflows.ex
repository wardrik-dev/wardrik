defmodule WardrikWeb.Workflows do
  @moduledoc """
  Turns on the Workflows page, where people write, run and follow workflows. A workflow runs jobs
  in a fixed order, and each job has steps that ask agents or run commands.

  The page edits each workflow as YAML, in the same form as a workflow file, and checks it as you
  type. It saves and runs through Wardrik's `workflows.*` operations, and shows each run's jobs,
  steps and logs as they happen. A workflow in Wardrik's `:workflows` option can't be changed on
  the page, but you can save an edited copy under a new name.

  The assistant beside the page sees the open workflow, its unsaved edits and the open run, so it
  can explain them. When the assistant calls the tool `workflows_put`, the editor shows the
  assistant's workflow. The call goes ahead only when the person presses Save.

  A workflow with a webhook shows the URL that services send its requests to, with a Copy button.

  The page needs two things from your app: the owners that the signed-in person may choose from,
  such as their orgs, and the public address of the Wardrik that the page shows. Implement this
  behaviour, then turn the page on in the router:

      wardrik_dashboard "/wardrik",
        resolver: {MyAppWeb.WardrikResolver, []},
        settings: [workflows: {MyApp.WardrikWorkflows, []}]

  Include `"deployment"` in the owners to show the workflows in Wardrik's `:workflows` option.
  """

  @typedoc "Your options, given in the router."
  @type opts() :: term()

  @doc "Returns the owners whose workflows the person may see, in the order the page lists them."
  @callback owners(Wardrik.Scope.t(), opts()) :: [String.t()]

  @doc """
  Returns the address that services reach the Wardrik at, without a trailing slash, such as
  `"https://agents.acme.example"`. The page adds each webhook's path to it. When you return `""`,
  the page shows the path alone.

  If your module doesn't define `base_url/2`, the page shows each webhook's path without an
  address, and the router logs one warning that names the module. A later 0.x release requires
  `base_url/2`.
  """
  @callback base_url(Wardrik.Scope.t(), opts()) :: String.t()

  @optional_callbacks base_url: 2
end
