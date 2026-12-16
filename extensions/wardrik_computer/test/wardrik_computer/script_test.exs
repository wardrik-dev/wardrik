defmodule WardrikComputer.ScriptTest do
  use ExUnit.Case, async: true

  alias WardrikComputer.Script

  @paths Path.wildcard("priv/scripts/*.sh")

  for path <- @paths do
    name = Path.basename(path, ".sh")

    test "#{name} says what it does and what it takes, and parses as sh" do
      text = Script.read(unquote(name))
      assert text =~ ~r/\A#!\/bin\/sh\n# summary: .+\n# args: .+\n\n/
      assert System.cmd("sh", ["-n", unquote(path)], stderr_to_stdout: true) == {"", 0}
    end
  end

  test "a script gets its arguments, whatever characters they have" do
    [program | args] = Script.build_argv("image-read", ["it's $HOME/none", "9"])
    assert {output, 1} = System.cmd(program, args, stderr_to_stdout: true)
    assert output =~ "it's $HOME/none"
  end

  @tag :tmp_dir
  test "HOME is /tmp for a user without a name, and nothing is printed", %{tmp_dir: directory} do
    path = Path.join(directory, "id")
    File.write!(path, "#!/bin/sh\necho 'id: cannot find name' >&2\nexit 1\n")
    File.chmod!(path, 0o755)

    env = ["-i", "PATH=#{directory}:#{System.get_env("PATH")}"]
    argv = Script.build_argv("shell-run", ["echo $HOME"])
    assert System.cmd("env", env ++ argv, stderr_to_stdout: true) == {"/tmp\n", 0}
  end
end
