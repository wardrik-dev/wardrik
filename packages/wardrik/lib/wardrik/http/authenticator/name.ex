defmodule Wardrik.HTTP.Authenticator.Name do
  @moduledoc """
  What `c:Wardrik.HTTP.Authenticator.name_principal/2` gets: the tool worker's `scope`, and the ID
  of the `principal` that a call acts for.

      %Wardrik.HTTP.Authenticator.Name{scope: scope, principal: "acme/@cust_42"}
  """

  @enforce_keys [:scope, :principal]
  defstruct [:scope, :principal]

  @type t() :: %__MODULE__{scope: Wardrik.Scope.t(), principal: String.t()}
end
