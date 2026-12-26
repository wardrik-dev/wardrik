defmodule WardrikDaemon.CLI.Settings do
  @moduledoc false

  alias WardrikDaemon.CLI.Command
  alias WardrikDaemon.CLI.Context

  @group "Daemon"

  @doc "Returns the commands on the settings that can change while the daemon runs."
  @spec commands() :: [Command.t()]
  def commands do
    [
      %Command{
        name: "config show",
        group: @group,
        summary: "show the settings saved while the daemon runs, as JSON",
        details: [
          "Write them to a file, edit it, and save it with config save. With --json, also shows the",
          "settings that config.yaml has, which win over saved ones."
        ],
        run: &show/3
      },
      %Command{
        name: "config save",
        group: @group,
        arguments: "FILE",
        count: 1,
        summary: "replace the saved settings with those in FILE",
        details: [
          "FILE is YAML or JSON, with the keys of config.yaml. It replaces the settings saved before,",
          "so keep every setting you need in it. If one changed, the deployment restarts to use it."
        ],
        run: &save/3
      }
    ]
  end

  defp show([], _flags, cx) do
    with {:ok, answer} <- Context.call(cx, "config.read", %{}),
         do: Context.show(cx, answer, &print_saved(cx, &1))
  end

  defp print_saved(cx, %{"saved" => saved} = answer) do
    text = Jason.encode!(saved, pretty: true)
    Context.puts(cx, text)
    print_problem(answer)
  end

  defp print_problem(%{"problem" => problem}),
    do: IO.puts(:stderr, "The deployment runs without these settings, because #{problem}")

  defp print_problem(_answer), do: :ok

  defp save([file], _flags, cx) do
    with {:ok, settings} <- read_settings(file),
         {:ok, answer} <- Context.call(cx, "config.save", settings),
         do:
           Context.report_done(
             cx,
             answer,
             "Saved the settings. If one outside models changed, the deployment is restarting to use it."
           )
  end

  defp read_settings(file) do
    case YamlElixir.read_from_file(file) do
      {:ok, %{} = settings} ->
        {:ok, settings}

      {:ok, _other} ->
        {:error, "#{file} isn't settings: it must be a map with keys of config.yaml."}

      {:error, error} ->
        {:error, "#{file} isn't YAML: #{Exception.message(error)}"}
    end
  end
end
