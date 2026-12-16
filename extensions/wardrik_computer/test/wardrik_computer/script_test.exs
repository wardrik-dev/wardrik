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

  describe "install_commands/0" do
    @describetag :tmp_dir

    setup %{tmp_dir: home} do
      env = ["-i", "HOME=#{home}", "PATH=#{System.get_env("PATH")}"]
      install = Script.build_argv("shell-run", [Script.install_commands()])
      {"", 0} = System.cmd("env", env ++ install, stderr_to_stdout: true, cd: home)
      %{env: env}
    end

    defp run(env, command) do
      argv = Script.build_argv("shell-run", [command])
      System.cmd("env", env ++ argv, stderr_to_stdout: true)
    end

    test "lets every command find them, after the computer's own", %{env: env, tmp_dir: home} do
      for name <- ["wardrik-app-screenshot", "wardrik-app-record"],
          do: assert(run(env, "command -v #{name}") == {"#{home}/.wardrik/bin/#{name}\n", 0})

      assert run(env, "cat ~/.wardrik/directory") == {"#{home}\n", 0}
    end

    test "they say how to use them, and what's wrong with their arguments", %{env: env} do
      assert {"Usage:\n  wardrik-app-screenshot URL" <> _rest, 0} =
               run(env, "wardrik-app-screenshot --help")

      for {arguments, why} <- [
            {"screenshot http://a.test a.jpg", "The file must end in .png."},
            {"record http://a.test a.mp4", "The file must end in .gif or .webm."},
            {"screenshot http://a.test", "Give one URL and one file."},
            {"screenshot http://a.test a.png --zoom", "There's no option --zoom."},
            {"screenshot http://a.test a.png --fill '#n'", "--fill needs 2 value(s)."},
            {"screenshot http://a.test a.png --wait soon", "--wait takes milliseconds."},
            {"screenshot http://a.test a.png --size big", "--size takes a width and height"}
          ] do
        assert {output, 1} = run(env, "wardrik-app-#{arguments}")
        assert output =~ why
      end
    end
  end
end
