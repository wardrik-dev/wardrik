defmodule WardrikComputer.CommandTest do
  use ExUnit.Case, async: true

  alias WardrikComputer.Command

  test "a script has the user's home directory where HOME isn't set" do
    assert print_home([]) == print_home(["HOME="])
    assert "/" <> _path = print_home([])
  end

  test "a script keeps the HOME that is set" do
    assert print_home(["HOME=/work"]) == "/work"
  end

  defp print_home(env) do
    argv = ["-i", "PATH=" <> System.get_env("PATH")] ++ env ++ Command.shell("printf %s $HOME")
    {home, 0} = System.cmd("env", argv)
    home
  end
end
