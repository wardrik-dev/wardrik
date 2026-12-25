defmodule WardrikDaemon.CLI.MCP do
  @moduledoc """
  The commands that connect MCP clients, such as Claude Code and Codex, to the daemon.

  `wardrik mcp serve` is an MCP server over stdio. A client starts it as a command:

      claude mcp add --scope user wardrik -- wardrik mcp serve

    * It reads one JSON-RPC message per line from standard input and sends each one to the
      daemon's `/mcp`. It writes each answer to standard output on its own line.
    * The daemon answers every message. It serves the same tools, checks access and records the
      audit entry as it does for a client connected over HTTP.
    * It reaches the daemon as the other commands do: with the token in `cli_token`, read again
      for each message so a restarted daemon still answers, or with `WARDRIK_URL`, with the token
      in it or in `WARDRIK_TOKEN`.
    * It relays up to 16 messages at once, so a long tool call doesn't hold up the others. Each
      relay runs under a `Task.Supervisor`. A relay that crashes is logged, and the others go on.
    * If the daemon isn't running, it answers each request with an error that says how to start
      the daemon, and keeps running.
    * It stops when standard input closes, after it writes the answers it's waiting for.

  `wardrik mcp` shows the command that connects each MCP client it finds. See
  `WardrikDaemon.Setup.MCPClients`.
  """

  alias WardrikDaemon.CLI.Command
  alias WardrikDaemon.CLI.Context
  alias WardrikDaemon.Client
  alias WardrikDaemon.Setup.Machine
  alias WardrikDaemon.Setup.MCPClients

  @unavailable -32_000
  @concurrency 16

  @doc "Returns the commands that connect MCP clients."
  @spec commands() :: [Command.t()]
  def commands do
    [
      %Command{
        name: "mcp",
        group: "Set up",
        summary: "show how to connect the MCP clients found here, such as Claude Code",
        run: &show_connections/3
      },
      %Command{
        name: "mcp serve",
        group: "Set up",
        summary: "serve the daemon to an MCP client over stdio",
        details: [
          "An MCP client runs it as a command:",
          "claude mcp add --scope user wardrik -- wardrik mcp serve",
          "The client can do everything the wardrik command can. To limit what it can do, set",
          "WARDRIK_URL to the daemon's URL with a token made by wardrik token create in it."
        ],
        run: &serve/3
      }
    ]
  end

  defp show_connections([], _flags, cx) do
    commands =
      cx.env
      |> Machine.new(cx.dirs)
      |> MCPClients.detect()
      |> MCPClients.plan(%{})
      |> Enum.map(fn {:command, command, why} -> %{"command" => command, "why" => why} end)

    Context.show(cx, commands, &print_connections(cx, &1))
  end

  defp print_connections(cx, []) do
    Context.puts(cx, [
      "Found no MCP client here that #{cx.program} knows how to connect. In your client, add ",
      "this command as an MCP server: ",
      Owl.Data.tag("#{cx.program} mcp serve", :cyan)
    ])
  end

  defp print_connections(cx, commands) do
    for %{"command" => command, "why" => why} <- commands,
        do:
          Context.puts(cx, [Owl.Data.tag(command, :cyan), "\n", Owl.Data.tag(why, :light_black)])
  end

  defp serve([], _flags, cx) do
    # A command has no tree. This lives as long as the command.
    # credo:disable-for-next-line Wardrik.Credo.Check.SupervisedProcesses
    {:ok, relays} = Task.Supervisor.start_link()
    messages = read_messages()

    relays
    |> Task.Supervisor.async_stream_nolink(
      messages,
      &relay_message(cx, &1),
      ordered: false,
      max_concurrency: @concurrency,
      timeout: :infinity
    )
    |> Stream.run()
  end

  defp read_messages do
    :stdio
    |> IO.stream(:line)
    |> Stream.map(&String.trim/1)
    |> Stream.reject(&(&1 == ""))
  end

  defp relay_message(cx, message) do
    with {:ok, client} <- Context.client(cx),
         {:ok, answer} <- Client.mcp(client, message) do
      write_answer(answer)
    else
      {:error, why} -> write_error(message, why)
      {:error, _type, why} -> write_error(message, why)
    end
  end

  defp write_answer(nil), do: :ok
  defp write_answer(answer), do: IO.write([answer, "\n"])

  defp write_error(message, why) do
    case JSON.decode(message) do
      {:ok, %{"id" => id}} ->
        %{"jsonrpc" => "2.0", "id" => id, "error" => %{"code" => @unavailable, "message" => why}}
        |> JSON.encode!()
        |> write_answer()

      _notification ->
        :ok
    end
  end
end
