defmodule WardrikDaemon.HelpTools do
  @moduledoc """
  The `help` tools: an agent answers how Wardrik works and where this deployment keeps things.

      tools: [help]

  | Tool | What it does |
  | --- | --- |
  | `wardrik_about` | This deployment's name, version, org, URLs, and where its config, agent files, keys, store and logs are. |
  | `wardrik_doctor` | Runs the checks `wardrik doctor` runs: the config, keys, MCP servers, channels and agent files. |
  | `docs_search` | Finds the documentation pages that answer a question, with each page's URL. |
  | `docs_read` | Reads one documentation page as Markdown. |

  The documentation comes from the daemon's `WardrikDaemon.Docs`, as the `docs.search` and
  `docs.read` operations read it.
  """

  @behaviour Wardrik.Capability

  alias Wardrik.Error
  alias Wardrik.Tool
  alias WardrikDaemon.Config
  alias WardrikDaemon.Dirs
  alias WardrikDaemon.Docs

  @impl Wardrik.Capability
  def tools(_context, opts) do
    daemon = Keyword.fetch!(opts, :daemon)

    [
      Tool.new!(
        name: "wardrik_about",
        description:
          "Read this deployment's name, version, org and URLs, and where its config.yaml, agent files, env file, keys, store and logs are.",
        schema: %{"type" => "object", "properties" => %{}},
        run: fn _args, _context -> {:ok, about(daemon)} end,
        annotations: [read_only: true, idempotent: true]
      ),
      Tool.new!(
        name: "wardrik_doctor",
        description:
          "Check this deployment as wardrik doctor does: its env file, config.yaml, vault, MCP servers, channels, harnesses and agent files. Answers each check as ok, warn or fail, with what it found.",
        schema: %{"type" => "object", "properties" => %{}},
        run: fn _args, _context -> {:ok, %{"checks" => checks(daemon.env)}} end,
        annotations: [read_only: true, idempotent: true, timeout: 60_000]
      ),
      Tool.new!(
        name: "docs_search",
        description:
          "Search the documentation. Answers the pages that best match, each with its title, URL and description. Read a page with docs_read before you answer from it, and give the person its URL.",
        schema: %{
          "type" => "object",
          "required" => ["query"],
          "properties" => %{
            "query" => %{
              "type" => "string",
              "description" => "What to look for, as triggers or edit an agent file"
            }
          }
        },
        run: fn %{"query" => query}, _context ->
          daemon.docs
          |> Docs.search(query)
          |> answer_with_message()
        end,
        annotations: [read_only: true, idempotent: true, open_world: true]
      ),
      Tool.new!(
        name: "docs_read",
        description: "Read a page of the documentation as Markdown, by the URL docs_search gave.",
        schema: %{
          "type" => "object",
          "required" => ["url"],
          "properties" => %{"url" => %{"type" => "string", "description" => "The page's URL"}}
        },
        run: fn %{"url" => url}, _context ->
          daemon.docs
          |> Docs.read(url)
          |> answer_with_message()
        end,
        annotations: [read_only: true, idempotent: true, open_world: true]
      )
    ]
  end

  defp about(%{config: config, dirs: %Dirs{} = dirs, web: web}) do
    url = Config.base_url(config)

    %{
      "name" => config.name,
      "version" => to_string(Application.spec(:wardrik_daemon, :vsn)),
      "org" => config.org,
      "url" => url,
      "dashboard" => web && String.trim_trailing(url, "/") <> "/web",
      "config_file" => Dirs.config(dirs, "config.yaml"),
      "agent_files" => Dirs.config(dirs, "agents"),
      "policy_files" => Dirs.config(dirs, "policies"),
      "workflow_files" => Dirs.config(dirs, "workflows"),
      "env_file" => dirs.env_file,
      "keys" => dirs.data_home,
      "store" => store(config, dirs),
      "logs" => dirs.state,
      "docs" => "https://docs.wardrik.tech"
    }
  end

  defp checks(env) do
    for {status, check, found} <- WardrikDaemon.Doctor.run(env),
        do: %{"status" => to_string(status), "check" => check, "found" => found}
  end

  defp store(%Config{storage: nil}, dirs), do: "on this machine's disk, in #{dirs.data}"
  defp store(%Config{storage: {kind, _settings}}, _dirs), do: "in #{kind}"

  defp answer_with_message({:ok, answer}), do: {:ok, answer}
  defp answer_with_message({:error, %Error{message: message}}), do: {:error, message}
end
