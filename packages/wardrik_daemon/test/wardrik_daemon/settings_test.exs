defmodule WardrikDaemon.SettingsTest do
  use ExUnit.Case, async: true

  alias WardrikDaemon.Settings

  test "a computer has a test, and other settings don't" do
    assert Settings.test_label("computers") == "Test"

    for kind <- Settings.kinds() -- ["computers"],
        do: assert(Settings.test_label(kind) == nil)
  end

  test "each starter computer is input that saves a computer" do
    input = Settings.input("computers")
    root = JSV.build!(input)
    assert Enum.map(input["examples"], & &1["name"]) == ~w(debian node python)

    for example <- input["examples"],
        do: assert({:ok, _valid} = JSV.validate(example, root))
  end

  test "each example of a request's body in the API's description fits the body's schema" do
    description =
      :wardrik_daemon
      |> Application.app_dir("priv/openapi.json")
      |> File.read!()
      |> JSON.decode!()

    schemas = description["components"]["schemas"]
    path = "/v1/owners/{owner}/computers/{name}"
    keys = [path, "put", "requestBody", "content", "application/json"]
    body = get_in(description["paths"], keys)
    assert body["schema"] == %{"$ref" => "#/components/schemas/computer_input"}

    root = JSV.build!(schemas["computer_input"])

    for {_name, %{"value" => example}} <- body["examples"],
        do: assert({:ok, _valid} = JSV.validate(example, root))
  end
end
