defmodule WardrikWeb.Suggestions do
  @moduledoc """
  Shows suggestions on the Approvals page. Agents suggest ways to help with their tool `suggest`,
  and the page shows each open suggestion as a card. The person accepts it, which runs its steps
  as them, or declines it with a note that agents read.

  The page needs the owners whose suggestions the signed-in person may decide, such as the person
  and their orgs. Implement this behaviour, then give it to the router:

      wardrik_dashboard "/wardrik",
        resolver: {MyAppWeb.WardrikResolver, []},
        suggestions: {MyApp.WardrikSuggestions, []}

  Without it, the page shows only the person's own suggestions. The page skips an owner whose
  suggestions the person may not list.
  """

  @typedoc "Your options, as given in the router."
  @type opts() :: term()

  @doc "Returns the owners whose suggestions the person may decide, in the order the page lists them."
  @callback owners(Wardrik.Scope.t(), opts()) :: [String.t()]
end
