defmodule WardrikComputer.Script do
  @moduledoc """
  The shell scripts that run in computers, one file each in `priv/scripts`.

  Each is named by its subject, then what it does to it, such as `job-stop.sh`. It starts with a
  `summary` and its `args`.

  The scripts are sent to a computer as text, so nothing is installed there. A computer may start
  from any image, so each is for plain `sh` and can't call another by name. `env-set.sh` runs
  first in each, so `HOME` is always set.

  The files in `priv/commands` are for the agent: commands it can run by name in its computer, such
  as `wardrik-app-screenshot`. A template's setup installs them in `~/.wardrik/bin`, which is on
  the `PATH` of every command.
  """

  @pattern Application.app_dir(:wardrik_computer, "priv/scripts/*.sh")
  @paths Path.wildcard(@pattern)

  for path <- @paths, do: @external_resource(path)

  @commands_pattern Application.app_dir(:wardrik_computer, "priv/commands/*")
  @command_paths Path.wildcard(@commands_pattern)

  for path <- @command_paths, do: @external_resource(path)

  @commands Map.new(@command_paths, &{Path.basename(&1), File.read!(&1)})

  @scripts Map.new(@paths, &{Path.basename(&1, ".sh"), File.read!(&1)})

  @doc "Returns the text of the script `name`."
  @spec read(String.t()) :: String.t()
  def read(name), do: Map.fetch!(@scripts, name)

  @doc """
  Returns the `argv` that runs the script `name` with `args`.

      WardrikComputer.Script.build_argv("job-stop", ["k1"])
  """
  @spec build_argv(String.t(), [String.t()]) :: [String.t(), ...]
  def build_argv(name, args), do: ["sh", "-c", read("env-set") <> read(name), name | args]

  @doc "Returns the shell command that installs the agent's commands. A template's setup starts with it."
  @spec install_commands() :: String.t()
  def install_commands do
    files =
      for {name, text} <- Enum.sort(@commands),
          do: "echo #{Base.encode64(text)} | base64 -d > \"$HOME/.wardrik/bin/#{name}\"\n"

    """
    : install the wardrik commands
    mkdir -p "$HOME/.wardrik/bin" && pwd > "$HOME/.wardrik/directory"
    #{files}chmod 755 "$HOME/.wardrik/bin"/*
    """
  end

  @doc false
  @spec __mix_recompile__?() :: boolean()
  def __mix_recompile__?,
    do: Path.wildcard(@pattern) != @paths or Path.wildcard(@commands_pattern) != @command_paths
end
