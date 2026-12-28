defmodule WardrikDaemon.Pack do
  @moduledoc """
  A pack: agents, their policies and files, workflows, and what they need, in one folder of text
  files.
  The format is described at https://github.com/wardrik-dev/packs/blob/main/FORMAT.md.

      {:ok, pack} =
        WardrikDaemon.Pack.read(%{
          "pack.yaml" => "name: release-watch\\nversion: 0.2.0\\n...",
          "agents/release-watch.md" => "---\\ntools: [self/*, files]\\n---\\nYou watch...",
          "policies/release-watch.yaml" => "allow: [self_trigger_set]\\n...",
          "files/release-watch/WATCHING.md" => "# Watching\\n\\n{{projects}}\\n"
        })

      {:ok, pack} =
        WardrikDaemon.Pack.render(pack, %{"projects" => "phoenixframework/phoenix"}, prefix: "mine-")

      [%{name: "mine-release-watch"}] = pack.agents

    * `{{name}}` in any file is a placeholder. `render/3` replaces each one it has a value for.
      A placeholder it has no value for becomes `<name>`, so a pack with unanswered inputs still
      reads. A preview shows a pack this way.
      A workflow's expressions, written `${{ }}`, aren't placeholders, and stay as they are.
    * `read/1` reads only `pack.yaml`. `render/3` reads the agents, policies and workflows too,
      and renames them. `WardrikDaemon.Pack.Names` describes the renaming. Installing checks each
      workflow, once every placeholder has a value. See `WardrikDaemon.Packs.Plan.check_ready/1`.
    * An account's `server` may list only `gated` and `except`, because those are the only
      settings an install adds to a server the person already has. `read/1` refuses a pack whose
      account lists any other setting. See `WardrikDaemon.Packs.Accounts`.
    * Files outside `pack.yaml`, `agents/`, `policies/`, `workflows/` and `files/` are kept but
      not read, such as the pack's `README.md`.
  """

  alias WardrikDaemon.AgentFile
  alias WardrikDaemon.Pack.Names

  @enforce_keys [:texts, :manifest]
  defstruct texts: %{}, manifest: %{}, agents: [], policies: [], workflows: []

  @typedoc """
  Each file's text, by its path in the pack, and the values that `pack.yaml` holds. Once rendered,
  also its agents, its policies and its workflows, by name, in name order.
  """
  @type t() :: %__MODULE__{
          texts: %{String.t() => String.t()},
          manifest: map(),
          agents: [agent()],
          policies: [{String.t(), map()}],
          workflows: [{String.t(), map()}]
        }

  @typedoc "An agent of the pack: its name, its frontmatter and its instructions."
  @type agent() :: %{name: String.t(), fields: map(), instructions: String.t()}

  @account_settings ~w(gated except)

  @placeholder ~r/(?<!\$)\{\{\s*([a-z0-9_.-]+)\s*\}\}/

  @doc """
  Reads a pack from its files' texts, by path. `pack.yaml` must name the pack and its version, and
  each account's `server` may list only `gated` and `except`.
  """
  @spec read(%{String.t() => String.t()}) :: {:ok, t()} | {:error, String.t()}
  def read(texts) do
    with {:ok, text} <- fetch_manifest(texts),
         {:ok, manifest} <- parse_yaml(mask_placeholders(text), "pack.yaml"),
         :ok <- check_manifest(manifest),
         :ok <- check_accounts(manifest),
         do: {:ok, %__MODULE__{texts: texts, manifest: manifest}}
  end

  @doc """
  Replaces each `{{name}}` in every file with `values["name"]`, and reads the agents, policies and
  workflows.
  A placeholder without a value becomes `<name>`.

  ## Options

    * `:as` - the name for the agent of a one-agent pack.
    * `:prefix` - text to put before the name of every agent.

  With either, the pack's policies, notify targets and `agent:NAME` references are renamed to
  match. See `WardrikDaemon.Pack.Names`.
  """
  @spec render(t(), %{String.t() => String.t()}, keyword()) :: {:ok, t()} | {:error, String.t()}
  def render(%__MODULE__{texts: texts}, values, opts \\ []) do
    rendered = Map.new(texts, fn {path, text} -> {path, fill_placeholders(text, values)} end)

    with {:ok, manifest} <- parse_yaml(rendered["pack.yaml"], "pack.yaml"),
         {:ok, agents} <- read_agents(rendered),
         {:ok, policies} <- read_policies(rendered),
         {:ok, workflows} <- read_workflows(rendered),
         pack = %__MODULE__{
           texts: rendered,
           manifest: manifest,
           agents: agents,
           policies: policies,
           workflows: workflows
         },
         {:ok, names} <- Names.new(pack, opts),
         do: {:ok, Names.rename(names, pack)}
  end

  @doc "Returns the names of the pack's inputs."
  @spec input_names(t()) :: [String.t()]
  def input_names(%__MODULE__{manifest: manifest}) do
    manifest
    |> Map.get("inputs", [])
    |> Enum.map(& &1["name"])
  end

  @doc "Returns what the pack needs: the map under `needs` in `pack.yaml`."
  @spec needs(t()) :: map()
  def needs(%__MODULE__{manifest: manifest}), do: Map.get(manifest, "needs", %{})

  @doc "Returns each file under `files/AGENT/` as the agent's name, the file's path and its text."
  @spec files(t()) :: [%{agent: String.t(), path: String.t(), content: String.t()}]
  def files(%__MODULE__{texts: texts}) do
    for {"files/" <> rest, text} <- Enum.sort(texts),
        [agent, path] <- [String.split(rest, "/", parts: 2)],
        do: %{agent: agent, path: path, content: text}
  end

  defp fetch_manifest(%{"pack.yaml" => text}) when is_binary(text), do: {:ok, text}
  defp fetch_manifest(_texts), do: {:error, "has no pack.yaml"}

  defp check_manifest(%{"name" => name, "version" => version})
       when is_binary(name) and is_binary(version),
       do: :ok

  defp check_manifest(_manifest), do: {:error, "has a pack.yaml without its name and version"}

  defp check_accounts(manifest) do
    accounts =
      manifest
      |> Map.get("needs", %{})
      |> Map.get("accounts", %{})

    refused =
      for {slot, %{"server" => %{} = server}} <- accounts,
          setting <- Map.keys(server),
          setting not in @account_settings,
          do: "accounts.#{slot}.server.#{setting}"

    case Enum.sort(refused) do
      [] ->
        :ok

      refused ->
        settings = Enum.join(refused, ", ")

        {:error,
         """
         has a pack.yaml that sets #{settings}. An account's server may list only gated and \
         except, because those are the only settings a pack adds to a server the person already \
         has\
         """}
    end
  end

  defp mask_placeholders(text), do: Regex.replace(@placeholder, text, "<\\1>")

  defp fill_placeholders(text, values) do
    Regex.replace(@placeholder, text, fn _whole, name -> Map.get(values, name, "<#{name}>") end)
  end

  defp parse_yaml(text, path) do
    case YamlElixir.read_from_string(text) do
      {:ok, %{} = parsed} -> {:ok, parsed}
      {:ok, nil} -> {:ok, %{}}
      {:ok, _other} -> {:error, "#{path} isn't a set of keys"}
      {:error, error} -> {:error, "#{path} isn't YAML: #{Exception.message(error)}"}
    end
  end

  defp read_agents(texts) do
    texts
    |> select_texts("agents/", ".md")
    |> Enum.reduce_while({:ok, []}, &read_agent/2)
    |> reverse_read()
  end

  defp read_policies(texts) do
    texts
    |> select_texts("policies/", ".yaml")
    |> Enum.reduce_while({:ok, []}, &read_policy/2)
    |> reverse_read()
  end

  defp read_workflows(texts) do
    texts
    |> select_texts("workflows/", ".yaml")
    |> Enum.reduce_while({:ok, []}, &read_workflow/2)
    |> reverse_read()
  end

  defp select_texts(texts, folder, extension) do
    for {path, text} <- Enum.sort(texts),
        String.starts_with?(path, folder),
        String.ends_with?(path, extension),
        name = name_text(path, folder, extension),
        not String.contains?(name, "/"),
        do: {path, name, text}
  end

  defp name_text(path, folder, extension) do
    path
    |> String.replace_prefix(folder, "")
    |> String.replace_suffix(extension, "")
  end

  defp read_agent({path, name, text}, {:ok, agents}) do
    case AgentFile.split(text) do
      {:ok, fields, body} ->
        {:cont, {:ok, [%{name: name, fields: fields, instructions: body} | agents]}}

      {:error, why} ->
        {:halt, {:error, "#{path} #{why}"}}
    end
  end

  defp read_policy({path, name, text}, {:ok, policies}) do
    case parse_yaml(text, path) do
      {:ok, policy} -> {:cont, {:ok, [{name, policy} | policies]}}
      {:error, why} -> {:halt, {:error, why}}
    end
  end

  defp read_workflow({path, name, text}, {:ok, workflows}) do
    case parse_yaml(text, path) do
      {:ok, fields} -> {:cont, {:ok, [{name, Map.put_new(fields, "name", name)} | workflows]}}
      {:error, why} -> {:halt, {:error, why}}
    end
  end

  defp reverse_read({:ok, items}), do: {:ok, Enum.reverse(items)}
  defp reverse_read({:error, why}), do: {:error, why}
end
