defmodule WardrikWeb.Policies do
  @moduledoc """
  Turns on the Policies page, where people read, edit and save the policies their agents name.

  The page edits each policy as YAML, in the same form as a policy file, and checks it as you
  type. It saves through Wardrik's `policies.*` operations. A policy in Wardrik's `:policies`
  option can't be changed on the page, but you can save an edited copy under a new name.

  The page needs one thing from your app: the owners that the signed-in person may choose from,
  such as their orgs. Implement this behaviour, then turn the page on in the router:

      wardrik_dashboard "/wardrik",
        resolver: {MyAppWeb.WardrikResolver, []},
        settings: [policies: {MyApp.WardrikPolicies, []}]

  Include `"deployment"` in the owners to show the policies in Wardrik's `:policies` option.
  """

  @typedoc "Your options, as given in the router."
  @type opts() :: term()

  @doc "Returns the owners whose policies the person may see, in the order the page lists them."
  @callback owners(Wardrik.Scope.t(), opts()) :: [String.t()]
end
