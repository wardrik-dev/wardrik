defmodule WardrikWeb.Knowledge do
  @moduledoc """
  Turns on the Knowledge page, where people write the conventions and documents that agents share.

  The page saves through Wardrik's `knowledge.*` operations. It needs one thing from your app: the
  owners that the signed-in person may choose from, such as their orgs. Implement this behaviour,
  then turn the page on in the router:

      wardrik_dashboard "/wardrik",
        resolver: {MyAppWeb.WardrikResolver, []},
        settings: [knowledge: {MyApp.WardrikKnowledge, []}]
  """

  @typedoc "Your options, as given in the router."
  @type opts() :: term()

  @doc "Returns the owners whose knowledge the person may see, in the order the page lists them."
  @callback owners(Wardrik.Scope.t(), opts()) :: [String.t()]
end
