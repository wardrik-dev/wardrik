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
    assert [_one | _more] = input["examples"]

    for example <- input["examples"],
        do: assert({:ok, _valid} = JSV.validate(example, root))
  end
end
