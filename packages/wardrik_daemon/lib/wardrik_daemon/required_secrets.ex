defmodule WardrikDaemon.RequiredSecrets do
  @moduledoc """
  The secrets a deployment needs, read from its files as they're written:

    * each `${NAME}` in `config.yaml` that the vault may hold;
    * the API key of each model provider that `defaults`, the gateway's fallbacks, an agent file,
      its `compaction` or a judge names, unless `models.endpoints` serves the model;
    * the token of each service that `services` names;
    * `BRAVE_API_KEY`, when an agent has `web_search`, and neither `brave` nor `services.web_search` is set;
    * `SPRITES_TOKEN`, when `config.yaml` names `computers` and gives them no `sprites.token` and
      no `kubernetes`;
    * the login of each registry that `sprites.registries` names;
    * the keys of `media`, when it gives none. See `WardrikDaemon.Config.Media`;
    * `EVENTS_SECRET`, when `events` gives no `secret`. See `WardrikDaemon.EventWebhook`.

  Each is a `WardrikDaemon.RequiredSecrets.Secret`, with where to get one from
  `WardrikDaemon.RequiredSecrets.Hints`. `wardrik vault setup` asks for those nothing holds.
  """

  alias WardrikDaemon.AgentFile
  alias WardrikDaemon.Config
  alias WardrikDaemon.Dirs
  alias WardrikDaemon.EventWebhook
  alias WardrikDaemon.RequiredSecrets.Hints
  alias WardrikDaemon.RequiredSecrets.Secret
  alias WardrikDaemon.SavedConfig

  @search_tools ["web_search", "*"]

  @doc """
  Returns each secret the deployment in `dirs` needs, once, in the order first found.

  ## Options

    * `:saved` - the settings that people saved, which fill in what `config.yaml` leaves out. See
      `WardrikDaemon.SavedConfig`. None unless set.
  """
  @spec list(Dirs.t(), saved: SavedConfig.settings()) :: [Secret.t()]
  def list(dirs, opts \\ []) do
    saved = Keyword.get(opts, :saved, %{})

    config =
      dirs
      |> read_config()
      |> SavedConfig.fill(saved)

    agents = read_agents(dirs)
    policies = read_policies(dirs)

    [
      list_config_secrets(dirs),
      list_model_secrets(config, agents, policies),
      list_service_secrets(config),
      list_search_secrets(config, agents),
      list_computer_secrets(config),
      list_registry_secrets(config),
      list_media_secrets(config),
      list_event_secrets(config)
    ]
    |> Enum.concat()
    |> merge_uses()
    |> Enum.map(&Hints.describe/1)
  end

  @doc """
  Returns each secret the deployment in `dirs` needs that isn't in `held`, a list of names. Takes the
  options of `list/2`.
  """
  @spec list_missing(Dirs.t(), [String.t()], saved: SavedConfig.settings()) :: [Secret.t()]
  def list_missing(dirs, held, opts \\ []) do
    dirs
    |> list(opts)
    |> Enum.reject(&(&1.name in held))
  end

  @doc "Returns whether the daemon reads `secret` only as it starts."
  @spec read_at_start?(Secret.t()) :: boolean()
  def read_at_start?(%Secret{uses: uses}),
    do: Enum.any?(uses, &String.starts_with?(&1, "config.yaml"))

  defp read_config(dirs) do
    case Config.read_yaml(dirs) do
      {:ok, yaml} -> yaml
      {:error, _why} -> %{}
    end
  end

  defp read_agents(dirs) do
    dirs
    |> Dirs.config("agents")
    |> Path.join("*.md")
    |> Path.wildcard()
    |> Enum.flat_map(&read_agent/1)
  end

  defp read_agent(path) do
    name = Path.basename(path, ".md")

    case AgentFile.read_fields(path) do
      {:ok, fields} -> [{name, fields}]
      {:error, _why} -> []
    end
  end

  defp read_policies(dirs) do
    dirs
    |> Dirs.config("policies")
    |> Path.join("*.{yaml,yml}")
    |> Path.wildcard()
    |> Enum.flat_map(&read_policy/1)
  end

  defp read_policy(path) do
    name =
      path
      |> Path.basename()
      |> Path.rootname()

    case YamlElixir.read_from_file(path) do
      {:ok, %{} = fields} -> [{name, fields}]
      _unread -> []
    end
  end

  defp list_config_secrets(dirs) do
    dirs
    |> Config.list_sealable_uses()
    |> Enum.map(fn {name, key} ->
      %Secret{
        name: name,
        purpose: choose_purpose(key),
        uses: ["config.yaml's #{key}"],
        ask: "The value config.yaml reads as ${#{name}}."
      }
    end)
  end

  defp choose_purpose(key) do
    words = String.split(key, ".")
    last = List.last(words)

    cond do
      last == "client_secret" -> "client_secret"
      last in ["secret", "signing_secret"] -> "signing_secret"
      "headers" in words -> "header"
      true -> "api_key"
    end
  end

  defp list_model_secrets(config, agents, policies) do
    endpoints = get_in(config, ["models", "endpoints"]) || %{}

    [
      list_config_models(config),
      Enum.flat_map(agents, &list_agent_models/1),
      Enum.flat_map(policies, &list_policy_models/1)
    ]
    |> Enum.concat()
    |> Enum.reject(fn {spec, _use} -> Map.has_key?(endpoints, spec) end)
    |> Enum.flat_map(&describe_model/1)
  end

  defp list_config_models(config) do
    default = get_in(config, ["defaults", "model"])

    fallbacks = get_in(config, ["models", "gateway", "fallbacks"]) || %{}

    fallback_uses =
      fallbacks
      |> Enum.flat_map(fn {model, others} -> [model | List.wrap(others)] end)
      |> Enum.map(&{&1, "the gateway's fallbacks"})

    compaction = read_compaction_model(config["defaults"])

    [{default, "the default model"}, {compaction, "the default compaction"} | fallback_uses]
  end

  defp list_agent_models({name, fields}) do
    notify_judges =
      fields
      |> Map.get("notify")
      |> List.wrap()
      |> Enum.filter(&(is_map(&1) and is_map(&1["judge"])))
      |> Enum.map(&{read_judge_model(&1["judge"]), "agent #{name}'s notify judge"})

    compaction = read_compaction_model(fields)

    [
      {fields["model"], "agent #{name}"},
      {compaction, "agent #{name}'s compaction"} | notify_judges
    ]
  end

  defp read_compaction_model(%{"compaction" => %{"model" => model}}), do: model
  defp read_compaction_model(_fields), do: nil

  defp list_policy_models({name, %{"judge" => judge}}) when is_map(judge),
    do: [{read_judge_model(judge), "policy #{name}'s judge"}]

  defp list_policy_models(_policy), do: []

  defp read_judge_model(judge), do: Map.get(judge, "model", %Wardrik.Policy.Judge{}.model)

  defp describe_model({spec, use}) when is_binary(spec) do
    with [provider_name, _model] <- String.split(spec, ":", parts: 2),
         {:ok, provider} <- find_provider(provider_name) do
      name = ReqLLM.Keys.env_var_name(provider)

      [
        %Secret{
          name: name,
          purpose: "api_key",
          uses: ["#{use}, #{spec}"],
          ask: "An API key for #{provider_name} models."
        }
      ]
    else
      _endpoint_or_unknown -> []
    end
  end

  defp describe_model(_none), do: []

  defp find_provider(name) do
    case Enum.find(ReqLLM.Providers.list(), &(Atom.to_string(&1) == name)) do
      nil -> :error
      provider -> {:ok, provider}
    end
  end

  defp list_service_secrets(%{"services" => %{} = services}) do
    for {tool, %{"bearer_token" => name}} <- services do
      %Secret{
        name: name,
        purpose: "api_key",
        uses: ["the deployment's #{tool} service"],
        ask: "The token that the #{tool} service accepts."
      }
    end
  end

  defp list_service_secrets(_config), do: []

  defp list_search_secrets(%{"services" => %{"web_search" => _service}}, _agents), do: []
  defp list_search_secrets(%{"brave" => %{"api_key" => _key}}, _agents), do: []

  defp list_search_secrets(_config, agents) do
    agents
    |> Enum.filter(fn {_name, fields} -> search?(fields) end)
    |> Enum.map(fn {name, _fields} ->
      %Secret{
        name: "BRAVE_API_KEY",
        purpose: "api_key",
        uses: ["agent #{name}'s web_search"],
        ask: "A Brave Search API key, for web_search."
      }
    end)
  end

  defp list_computer_secrets(%{"sprites" => %{"token" => _token}}), do: []
  defp list_computer_secrets(%{"kubernetes" => _kubernetes}), do: []

  defp list_computer_secrets(%{"computers" => %{} = computers}) when computers != %{} do
    [
      %Secret{
        name: "SPRITES_TOKEN",
        purpose: "api_key",
        uses: ["the computers agents work in"],
        ask: "A Sprites access token, for computers."
      }
    ]
  end

  defp list_computer_secrets(_config), do: []

  defp list_registry_secrets(%{"sprites" => %{"registries" => %{} = registries}}) do
    for {host, name} <- registries do
      %Secret{
        name: name,
        purpose: "api_key",
        uses: ["computers' images from #{host}"],
        ask: "The login for #{host} in the form USER:TOKEN, so computers can pull its images."
      }
    end
  end

  defp list_registry_secrets(_config), do: []

  defp list_media_secrets(config) do
    case Config.Media.read(config["media"]) do
      {:ok, storage} -> describe_media_secrets(storage)
      {:error, _why} -> []
    end
  end

  defp describe_media_secrets(storage) do
    storage
    |> Config.Media.list_secrets()
    |> Enum.map(&describe_media_secret/1)
  end

  defp describe_media_secret(name),
    do: %Secret{
      name: name,
      purpose: "api_key",
      uses: ["the images and videos agents share"],
      ask: "A key for the storage of the images and videos that agents share."
    }

  defp list_event_secrets(%{"events" => %{"secret" => _secret}}), do: []

  defp list_event_secrets(%{"events" => %{}}) do
    [
      %Secret{
        name: EventWebhook.secret(),
        purpose: "signing_secret",
        uses: ["the events posted to a URL"],
        ask:
          "A secret that signs the events that the deployment posts. Make up a long random one, and give the receiver the same."
      }
    ]
  end

  defp list_event_secrets(_config), do: []

  defp search?(fields) do
    fields
    |> Map.get("tools")
    |> List.wrap()
    |> WardrikDaemon.ToolSets.expand()
    |> Enum.any?(&(&1 in @search_tools))
  end

  defp merge_uses(secrets) do
    same_name = Enum.group_by(secrets, & &1.name)

    secrets
    |> Enum.map(& &1.name)
    |> Enum.uniq()
    |> Enum.map(&merge_secret(same_name, &1))
  end

  defp merge_secret(same_name, name) do
    [first | _rest] = same = Map.fetch!(same_name, name)

    uses =
      same
      |> Enum.flat_map(& &1.uses)
      |> Enum.uniq()

    %{first | uses: uses}
  end
end
