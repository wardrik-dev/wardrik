defmodule WardrikComputer.KeyTest do
  use ExUnit.Case, async: true

  alias Wardrik.Principal
  alias WardrikComputer.Key

  defmodule Source do
    @behaviour Wardrik.Keys

    @impl true
    def fetch(request, test) do
      send(test, {:asked, request})
      {:ok, "s3cret"}
    end
  end

  @key %Key{name: "MEDIA_TOKEN", option: :token, when_missing: "Files can't be shared"}

  test "asks for the key on behalf of its principal" do
    acme = %Principal{id: "acme"}
    assert Key.fetch(@key, keys: {Source, self()}, principal: acme) == {:ok, "s3cret"}
    assert_received {:asked, %Wardrik.Keys.Request{name: "MEDIA_TOKEN", principal: ^acme}}
  end

  test "never asks for a key on behalf of no one" do
    assert_raise KeyError, fn -> Key.fetch(@key, keys: {Source, self()}) end
    assert_raise MatchError, fn -> Key.fetch(@key, keys: {Source, self()}, principal: nil) end
    refute_received {:asked, _request}
  end
end
