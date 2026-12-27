defmodule Wardrik.HTTP.AuthenticatorTest do
  use ExUnit.Case, async: true

  alias Wardrik.HTTP.Authenticator.Name

  defmodule Session do
    use Wardrik.HTTP.Authenticator

    @impl Wardrik.HTTP.Authenticator
    def authenticate(_request, _opts), do: {:error, Wardrik.Error.new(:unauthorized, "No.")}
  end

  test "use names each principal for a worker by its ID" do
    scope = Wardrik.Scope.new(Wardrik, wardrik: :none, principal: "acme/@shop")
    name = %Name{scope: scope, principal: "acme/@maria"}

    assert Session.name_principal(name, []) == "acme/@maria"
  end
end
