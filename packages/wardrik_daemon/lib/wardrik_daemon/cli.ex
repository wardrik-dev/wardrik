defmodule WardrikDaemon.CLI do
  @moduledoc """
  The `wardrik` command, also installed as `rik`.

      wardrik agent ls
      wardrik ask triage "What's new?"
      wardrik approval approve triage CALL --json

    * Each command calls the daemon's HTTP API with the token in `cli_token`.
      `WARDRIK_URL`, with the token in it or in `WARDRIK_TOKEN`, points it at another daemon.
    * Every command takes `--json`.
    * An agent is a name: `triage` in the deployment's org, or `growth/triage` in another.
    * Commands on an agent take `--conversation ID`.
    * `serve`, `start`, `stop`, `pid`, `logs` and `service` are run by the `bin/wardrik` script.
  """

  alias WardrikDaemon.CLI.Access
  alias WardrikDaemon.CLI.Admin
  alias WardrikDaemon.CLI.Agents
  alias WardrikDaemon.CLI.APIs
  alias WardrikDaemon.CLI.Approvals
  alias WardrikDaemon.CLI.Broker
  alias WardrikDaemon.CLI.Channels
  alias WardrikDaemon.CLI.Command
  alias WardrikDaemon.CLI.Computers
  alias WardrikDaemon.CLI.Context
  alias WardrikDaemon.CLI.Dump
  alias WardrikDaemon.CLI.Files
  alias WardrikDaemon.CLI.Help
  alias WardrikDaemon.CLI.Knowledge
  alias WardrikDaemon.CLI.MCP
  alias WardrikDaemon.CLI.Packs
  alias WardrikDaemon.CLI.People
  alias WardrikDaemon.CLI.Policies
  alias WardrikDaemon.CLI.Servers
  alias WardrikDaemon.CLI.Settings
  alias WardrikDaemon.CLI.Suggestions
  alias WardrikDaemon.CLI.Tokens
  alias WardrikDaemon.CLI.Triggers
  alias WardrikDaemon.CLI.VaultSetup
  alias WardrikDaemon.CLI.Workflows

  @always [json: :boolean, help: :boolean]

  @doc "Returns every command, in the order help lists them within each group."
  @spec commands() :: [Command.t()]
  def commands,
    do:
      Admin.commands() ++
        Dump.commands() ++
        MCP.commands() ++
        Packs.commands() ++
        Agents.commands() ++
        Approvals.commands() ++
        Policies.commands() ++
        Suggestions.commands() ++
        Files.commands() ++
        Knowledge.commands() ++
        Triggers.commands() ++
        Workflows.commands() ++
        Servers.commands() ++
        Computers.commands() ++
        APIs.commands() ++
        Channels.commands() ++
        Broker.commands() ++
        Settings.commands() ++
        Access.commands() ++ VaultSetup.commands() ++ Tokens.commands() ++ People.commands()

  @doc """
  Runs the command `argv` names, then halts the VM with its exit status. `bin/wardrik` runs commands
  through this function.

  Logs go to standard error, since standard output carries what the command answers, such as
  its JSON or, for `mcp serve`, its MCP messages. If the reader of standard output closes it, such as
  `head`, the log drops the line that says the output closed.
  """
  @spec halt([String.t()]) :: no_return()
  def halt(argv) do
    {:ok, handler} = :logger.get_handler_config(:default)
    :ok = :logger.remove_handler(:default)

    :ok =
      :logger.add_handler(:default, :logger_std_h, %{handler | config: %{type: :standard_error}})

    :ok = :logger.add_handler_filter(:default, :closed_output, {&drop_closed_output/2, []})

    {:ok, _started} = Application.ensure_all_started([:req, :req_llm, :yaml_elixir, :owl, :k8s])
    status = main(argv)
    System.halt(status)
  end

  defp drop_closed_output(
         %{meta: %{mfa: {:user_drv, _function, _arity}}, msg: {_format, [:epipe]}},
         _extra
       ),
       do: :stop

  defp drop_closed_output(event, _extra), do: event

  @doc """
  Runs the command `argv` names. Returns the exit status.

  If standard output closes before the command finishes, for example when `head` has read enough,
  the command stops there and returns `0`, because the reader got what it asked for.

  ## Options

    * `:env` - the environment. `System.get_env/0` unless set.
    * `:terminal` - the terminal. `WardrikDaemon.CLI.Terminal.new/1` of the environment unless set.
  """
  @spec main([String.t()], keyword()) :: 0 | 1
  def main(argv, opts \\ []) do
    env = Keyword.get_lazy(opts, :env, &System.get_env/0)
    cx = Context.new(env)
    cx = %{cx | terminal: Keyword.get(opts, :terminal, cx.terminal)}

    case handle_run(route(cx, argv), cx) do
      :ok -> 0
      {:error, why} -> fail(cx, why)
    end
  catch
    :error, :terminated -> 0
  end

  defp fail(cx, why) do
    IO.puts(:stderr, "#{cx.program}: " <> why)
    1
  end

  defp route(_cx, []), do: :help
  defp route(_cx, ["help" | words]), do: {:help, words}

  defp route(_cx, argv) do
    case find_command(argv) do
      {command, rest} -> {:command, command, rest}
      nil -> {:help, argv}
    end
  end

  defp find_command(argv) do
    commands()
    |> Enum.map(&match(&1, argv))
    |> Enum.reject(&is_nil/1)
    |> Enum.max_by(fn {command, _rest} -> length(Command.words(command)) end, fn -> nil end)
  end

  defp match(%Command{shortcut: shortcut} = command, [shortcut | rest]) when shortcut != nil,
    do: {command, rest}

  defp match(command, argv) do
    words = Command.words(command)
    if Enum.take(argv, length(words)) == words, do: {command, Enum.drop(argv, length(words))}
  end

  defp handle_run(:help, cx), do: Help.all(cx, commands())
  defp handle_run({:help, []}, cx), do: Help.all(cx, commands())

  defp handle_run({:help, words}, cx) do
    case {find_command(words), under(words)} do
      {{command, []}, _namespace} -> Help.command(cx, command)
      {_found, [_ | _] = listed} -> Help.namespace(cx, Enum.join(words, " "), listed)
      _neither -> {:error, "#{Enum.join(words, " ")} isn't a command. See #{cx.program} help."}
    end
  end

  defp handle_run({:command, command, rest}, cx) do
    switches = command.switches ++ @always
    {flags, args, invalid} = OptionParser.parse(rest, strict: switches, aliases: command.aliases)
    flags = flag(flags, switches)
    run(command, args, flags, invalid, %{cx | json?: Map.get(flags, :json, false)})
  end

  # A :keep switch gives each of its values, in order.
  defp flag(flags, switches) do
    {kept, single} = Enum.split_with(flags, fn {name, _value} -> switches[name] == :keep end)

    kept
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Map.merge(Map.new(single))
  end

  defp run(command, _args, %{help: true}, _invalid, cx), do: Help.command(cx, command)

  defp run(_command, _args, _flags, [{flag, _value} | _rest], cx),
    do: {:error, "#{flag} isn't an option of that command. See #{cx.program} help."}

  defp run(%Command{run: nil} = command, _args, _flags, [], cx),
    do: {:error, "The #{cx.program} script runs that itself: #{cx.program} #{command.name}"}

  defp run(command, args, flags, [], cx) do
    if Command.takes?(command, length(args)),
      do: with(:ok <- command.run.(args, flags, cx), do: Approvals.footer(cx, command)),
      else: {:error, "Usage: #{cx.program} #{Command.usage(command)}"}
  end

  defp under(words) do
    Enum.filter(commands(), fn command ->
      Enum.take(Command.words(command), length(words)) == words and
        length(Command.words(command)) > length(words)
    end)
  end
end
