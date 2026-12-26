defmodule WardrikDaemon.CLI.Restart do
  @moduledoc """
  Has the running daemon read what a command changed in the config directory, and waits for it to
  restart when the change needs one. `wardrik init`, `wardrik pack install` and
  `wardrik broker connect` use it.

      :ok = WardrikDaemon.CLI.Restart.reload(cx, wrote)

  A reload that finds `config.yaml` or a policy changed restarts the daemon after it answers.
  The daemon makes a new CLI token as it starts, so a token other than the one read before the
  reload says that it restarted.
  """

  alias WardrikDaemon.CLI.Context
  alias WardrikDaemon.CLI.Terminal
  alias WardrikDaemon.CLIToken
  alias WardrikDaemon.Dirs

  @doc """
  Has the daemon read the config directory again, after a command wrote the paths `wrote`. Says
  each problem the daemon found, and waits for the daemon to restart when the change needs one.
  """
  @spec reload(Context.t(), [Path.t()]) :: :ok | {:error, String.t()}
  def reload(cx, wrote) do
    token = read_token(cx)

    with {:ok, answer} <- Context.call(cx, "deployment.reload", %{}) do
      for problem <- Map.get(answer, "problems", []),
          do: Context.puts(cx, [Owl.Data.tag("! ", :yellow), "The deployment ", problem])

      if restarts?(cx, wrote), do: await(cx, token), else: :ok
    end
  end

  @doc "Returns whether a reload restarts the daemon after `wrote`, the paths a command wrote."
  @spec restarts?(Context.t(), [Path.t()]) :: boolean()
  def restarts?(cx, wrote) do
    wrote
    |> Enum.map(&Path.relative_to(&1, cx.dirs.config))
    |> Enum.any?(&(&1 == "config.yaml" or String.starts_with?(&1, "policies/")))
  end

  @doc "Returns the CLI token the daemon made as it last started."
  @spec read_token(Context.t()) :: {:ok, %{url: String.t(), secret: String.t()}} | :error
  def read_token(cx) do
    cx.dirs
    |> Dirs.data_home("cli_token")
    |> CLIToken.read()
  end

  @doc "Waits up to a minute for the daemon to restart after `token`, then for it to answer."
  @spec await(Context.t(), {:ok, %{url: String.t(), secret: String.t()}} | :error) ::
          :ok | {:error, String.t()}
  def await(cx, token) do
    _restarted =
      Terminal.spinning(cx.terminal, "Waiting for the daemon to restart", fn ->
        retry(60, fn -> find_new_token(cx, token) end)
      end)

    await_answer(cx)
  end

  @doc "Waits up to a minute for the daemon to answer. If it doesn't, says what it logged last."
  @spec await_answer(Context.t()) :: :ok | {:error, String.t()}
  def await_answer(cx) do
    answered =
      Terminal.spinning(cx.terminal, "Waiting for the daemon to answer", fn ->
        retry(60, fn -> Context.call(cx, "deployment.nodes", %{}) end)
      end)

    case answered do
      {:ok, _nodes} -> :ok
      {:error, _silent} -> {:error, "The daemon didn't answer in a minute. #{describe_log(cx)}"}
    end
  end

  @doc "Calls `check` until it returns something other than an error, at most `tries` times, a second apart."
  @spec retry(pos_integer(), (-> term())) :: term()
  def retry(1, check), do: check.()

  def retry(tries, check) do
    with {:error, _why} <- check.() do
      Process.sleep(1_000)
      retry(tries - 1, check)
    end
  end

  defp find_new_token(cx, last) do
    case read_token(cx) do
      ^last -> {:error, "The daemon hasn't restarted."}
      :error -> {:error, "The daemon has no token."}
      {:ok, token} -> {:ok, token}
    end
  end

  defp describe_log(cx) do
    pattern = Path.join([cx.dirs.state, "log", "erlang.log.*"])

    case Path.wildcard(pattern) do
      [] ->
        "It logged nothing to #{Path.join(cx.dirs.state, "log")}."

      logs ->
        log = Enum.max_by(logs, &File.stat!(&1, time: :posix).mtime)

        last =
          log
          |> File.read!()
          |> String.split("\n", trim: true)
          |> Enum.take(-10)

        "The end of its log, #{log}:\n\n  #{Enum.join(last, "\n  ")}\n\nMore: #{cx.program} logs"
    end
  end
end
