defmodule WardrikWeb.OwnerSection do
  @moduledoc """
  One owner's items on a page that lists every owner's items, such as the Workflows page.

    * `:owner` - the owner, such as `"deployment"`, an org or a person. `nil` on a page whose
      items have no owner, such as the prices page, which lists its items as one section.
    * `:name` - what the page calls the owner: "Me" for the signed-in person, "Whole deployment"
      for `"deployment"`, and the org's name for an org.
    * `:audience` - who can use the owner's items, such as "Only you".
    * `:items` - the owner's items, as the page's list operation returns them.
  """

  @enforce_keys [:owner, :name, :audience, :items]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{
          owner: String.t() | nil,
          name: String.t(),
          audience: String.t(),
          items: [map()]
        }
end
