defmodule WardrikDaemon.Config.Runners do
  @moduledoc """
  Reads `config.yaml`'s `runners`: the machines that the `run:` steps of workflow jobs run on. A
  job's `runs-on` names a runner.

      computers:
        app:
          image: ubuntu:24.04
      runners:
        app: {computer: app}
        here: {local: true}

  Each runner has one of these keys:

    * `computer` - the name of a computer in `computers`. Each workflow run gets a computer of
      its own, made from that computer's settings, and deleted when the run ends. Jobs of one
      run with the same `runs-on` share the computer, so they share its files.
    * `local: true` - steps run as commands on the machine that the daemon runs on. Each step acts
      as the user that the daemon runs as. Each workflow run gets a directory of its own under the
      daemon's data directory, and the directory is deleted when the run ends. Declare a local
      runner only when the people who write workflows may run commands as that user.

  Runners belong to the deployment. Of the built-in roles, only `admin` and `operator` can use
  them. A binding in `deployment` gives another role `use` on a runner. See
  `WardrikDaemon.Config.Access`.
  """

  alias WardrikDaemon.Config.Options

  @typedoc "A runner by name: the computer it makes machines from, or `:local`."
  @type t :: [{String.t(), {:computer, String.t()} | :local}]

  @doc "Returns the runners `section` names, or the key that doesn't read."
  @spec read(map() | nil, [String.t()]) :: {:ok, t()} | {:error, String.t()}
  def read(section, computers), do: Options.each(section || %{}, &read_runner(&1, &2, computers))

  @doc """
  Returns the runners in the shape of Wardrik's `:runners` option. A local runner keeps its
  machines in `root/NAME`; a computer runner makes them with the `WardrikComputer` named
  `computers`.
  """
  @spec build(t(), %{root: Path.t(), computers: atom()}) :: [{String.t(), {module(), keyword()}}]
  def build(runners, %{root: root, computers: computers}) do
    for {name, runner} <- runners, do: {name, build_runner(name, runner, root, computers)}
  end

  defp build_runner(name, :local, root, _computers),
    do: {Wardrik.Runner.Local, root: Path.join(root, name)}

  defp build_runner(_name, {:computer, template}, _root, computers),
    do: {WardrikComputer.Runner, name: computers, template: template}

  defp read_runner(name, %{"computer" => computer} = runner, computers)
       when map_size(runner) == 1 do
    if computer in computers,
      do: {:ok, {:computer, computer}},
      else:
        {:error,
         "runners.#{name}: computers has no computer called #{computer}. Add it to computers, " <>
           "or name one that computers has."}
  end

  defp read_runner(_name, %{"local" => true} = runner, _computers) when map_size(runner) == 1,
    do: {:ok, :local}

  defp read_runner(name, _runner, _computers),
    do:
      {:error,
       "runners.#{name} needs exactly one of computer: NAME, which names a computer in " <>
         "computers, or local: true."}
end
