defmodule WardrikDaemon.Setup.MCPClients do
  @moduledoc """
  Shows how to connect each MCP client it finds on `PATH` to the daemon. It finds Claude Code
  (`claude`) and Codex (`codex`).

  It asks nothing. For each client, it shows the command that adds `wardrik mcp serve` as one of
  the client's MCP servers. Setup never runs the command: the person runs it.

    * The command names `wardrik` by its path on `PATH`, since clients can start their servers
      with a shorter `PATH` than the shell's.
    * Claude Code adds the server for the user, so it works in every project.
    * The client gets the same access as the `wardrik` command: the deployment's admin.
  """

  @behaviour WardrikDaemon.Setup.Step

  alias WardrikDaemon.Setup.Machine

  @clients [
    %{program: "claude", name: "Claude Code", add: "claude mcp add --scope user wardrik --"},
    %{program: "codex", name: "Codex", add: "codex mcp add wardrik --"}
  ]

  @impl WardrikDaemon.Setup.Step
  def detect(%Machine{} = machine) do
    program = find_program(machine)
    clients = Enum.filter(@clients, &Machine.executable(machine, &1.program))
    %{serve: "#{program} mcp serve", clients: clients}
  end

  @impl WardrikDaemon.Setup.Step
  def questions(_found), do: []

  @impl WardrikDaemon.Setup.Step
  def plan(%{serve: serve, clients: clients}, _answers) do
    for client <- clients,
        do:
          {:command, "#{client.add} #{serve}",
           "Connects #{client.name} to the daemon. It can do everything the wardrik command can."}
  end

  defp find_program(machine) do
    program = Map.get(machine.env, "WARDRIK_PROGRAM", "wardrik")
    Machine.executable(machine, program) || program
  end
end
