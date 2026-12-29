defmodule Wardrik.OAuth.Resolver.Request do
  @moduledoc """
  A user's sign-in that needs an OAuth app. `c:Wardrik.OAuth.Resolver.provider/2` gets the `name`
  of the service and the `principal` who signs in.

  [Credentials](credentials.md) introduces sign-in and providers.

      %Wardrik.OAuth.Resolver.Request{name: "github", principal: %Wardrik.Principal{id: "user_42"}}
  """

  @enforce_keys [:name, :principal]
  defstruct [:name, :principal]

  @type t() :: %__MODULE__{name: String.t(), principal: Wardrik.Principal.t()}
end
