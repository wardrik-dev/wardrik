defmodule WardrikComputer.Script do
  @moduledoc """
  The shell scripts that run in computers, one file each in `priv/scripts`.

  Each is named by its subject, then what it does to it, such as `job-stop.sh`. It starts with a
  `summary` and its `args`.

  The scripts are sent to a computer as text, so nothing is installed there. A computer may start
  from any image, so each is for plain `sh` and can't call another by name. `home-set.sh` runs
  first in each, so `HOME` is always set.
  """

  @pattern Application.app_dir(:wardrik_computer, "priv/scripts/*.sh")
  @paths Path.wildcard(@pattern)

  for path <- @paths, do: @external_resource(path)

  @scripts Map.new(@paths, &{Path.basename(&1, ".sh"), File.read!(&1)})

  @doc "Returns the text of the script `name`."
  @spec read(String.t()) :: String.t()
  def read(name), do: Map.fetch!(@scripts, name)

  @doc """
  Returns the `argv` that runs the script `name` with `args`.

      WardrikComputer.Script.build_argv("job-stop", ["k1"])
  """
  @spec build_argv(String.t(), [String.t()]) :: [String.t(), ...]
  def build_argv(name, args), do: ["sh", "-c", read("home-set") <> read(name), name | args]

  @doc false
  @spec __mix_recompile__?() :: boolean()
  def __mix_recompile__?, do: Path.wildcard(@pattern) != @paths
end
