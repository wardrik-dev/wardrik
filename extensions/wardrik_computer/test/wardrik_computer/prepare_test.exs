defmodule WardrikComputer.PrepareTest do
  use ExUnit.Case, async: true

  alias WardrikComputer.Template
  alias WardrikComputer.Test.Local

  @moduletag :tmp_dir

  test "prepares a template's computers by opening one, then deletes that one", context do
    name = Module.concat(__MODULE__, "T#{context.line}")
    adapter = {Local, root: context.tmp_dir, test: self(), list: fn -> {:ok, []} end}
    start_supervised!({WardrikComputer, name: name, adapter: adapter, templates: []})
    template = Template.new!("api", image: "node:24")

    assert WardrikComputer.prepare(name, template) == :ok
    assert_receive {:deleted, "prepare-" <> _digest = id}
    home = Path.join([context.tmp_dir, "home", id])
    assert File.dir?(home)
  end
end
