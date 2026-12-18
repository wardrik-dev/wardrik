defmodule WardrikWeb.SettingPage do
  @moduledoc false

  # The dashboard's settings pages, in navigation order. Each is on when the router's `:settings`
  # names a module for its key. `named` is what the page calls an item's name, and `copies` is
  # whether a read-only item can be saved as a new one.

  @enforce_keys [:key, :path, :label, :lead, :behaviour, :live]
  defstruct [
    :key,
    :path,
    :label,
    :lead,
    :behaviour,
    :live,
    noun: nil,
    named: "name",
    copies: true
  ]

  @type t() :: %__MODULE__{
          key: atom(),
          path: String.t(),
          label: String.t(),
          lead: String.t(),
          behaviour: module(),
          live: module(),
          noun: String.t() | nil,
          named: String.t(),
          copies: boolean()
        }

  @pages [
    %{
      key: :knowledge,
      path: "knowledge",
      label: "Knowledge",
      behaviour: WardrikWeb.Knowledge,
      live: WardrikWeb.KnowledgeLive,
      lead:
        "What every agent should know. Agents read AGENTS.md before every turn, so keep it short: how you write, and what needs approval. They search the other files when they need them."
    },
    %{
      key: :policies,
      path: "policies",
      label: "Policies",
      behaviour: WardrikWeb.Policies,
      live: WardrikWeb.PoliciesLive,
      lead:
        "Policies decide which tool calls run, which need a person's approval, and which are refused. An agent uses a policy when its definition sets policy to the policy's name."
    },
    %{
      key: :servers,
      path: "servers",
      label: "MCP servers",
      noun: "server",
      behaviour: WardrikWeb.Settings,
      live: WardrikWeb.SettingsLive,
      lead:
        "MCP servers that agents can use. To give an agent a server's tools, add name/* to the agent's tools."
    },
    %{
      key: :secrets,
      path: "secrets",
      label: "Secrets",
      noun: "secret",
      behaviour: WardrikWeb.Settings,
      live: WardrikWeb.SettingsLive,
      lead:
        "Secrets, like API keys, that agents and MCP servers use. Their values are never shown."
    },
    %{
      key: :notify_targets,
      path: "notify",
      label: "Notify targets",
      noun: "notify target",
      behaviour: WardrikWeb.Settings,
      live: WardrikWeb.SettingsLive,
      lead:
        "Webhooks that get a notice when an agent parks, fails or finishes. An agent sends to a target when its definition sets notify to the target's name."
    },
    %{
      key: :oauth_apps,
      path: "oauth",
      label: "OAuth apps",
      noun: "OAuth app",
      behaviour: WardrikWeb.Settings,
      live: WardrikWeb.SettingsLive,
      lead:
        "OAuth apps that people use to connect their accounts, such as Google or GitHub. Agents then call the service as the person who connected."
    },
    %{
      key: :computers,
      path: "computers",
      label: "Computers",
      noun: "computer",
      behaviour: WardrikWeb.Settings,
      live: WardrikWeb.SettingsLive,
      lead:
        "Computers that agents work in, to run commands, write code and serve apps. To give an agent a computer, add the computer's name to the agent's tools."
    },
    %{
      key: :apis,
      path: "apis",
      label: "APIs",
      noun: "API",
      behaviour: WardrikWeb.Settings,
      live: WardrikWeb.SettingsLive,
      lead:
        "HTTP APIs that agents call, from an OpenAPI or Discovery description at a URL. Each of the API's operations is a tool. To give an agent an API, add the API's name to the agent's tools."
    },
    %{
      key: :channels,
      path: "channels",
      label: "Channels",
      noun: "channel",
      behaviour: WardrikWeb.Settings,
      live: WardrikWeb.SettingsLive,
      lead:
        "Chat apps, such as Slack apps, that people reach agents through. An org's serves its agents, and the deployment's serves every org's. Seal its secrets first, and give their names. To make one available to an agent, add its name to the agent's channels."
    },
    %{
      key: :prices,
      path: "prices",
      label: "Model prices",
      noun: "price",
      named: "model",
      copies: false,
      behaviour: WardrikWeb.Settings,
      live: WardrikWeb.SettingsLive,
      lead:
        "What models cost, for models that the catalog has no price for, such as a coding plan's. Name a model as agents do, for example zai_coding_plan:glm-5.3-flash. A new price applies from each agent's next turn, and costs already recorded don't change."
    },
    %{
      key: :connections,
      path: "connections",
      label: "Connections",
      behaviour: WardrikWeb.Connections,
      live: WardrikWeb.ConnectionsLive,
      lead:
        "Your accounts on other services, such as Google or GitHub. When you connect an account, agents can call that service as you."
    }
  ]

  @doc "Returns every settings page."
  @spec all() :: [t()]
  def all, do: Enum.map(@pages, &struct!(__MODULE__, &1))

  @doc "Returns the settings page for `key`."
  @spec fetch!(atom()) :: t()
  def fetch!(key),
    do: Enum.find(all(), &(&1.key == key)) || raise(ArgumentError, "no page #{key}")

  @doc "Returns the keys the router's `:settings` takes."
  @spec keys() :: [atom()]
  def keys, do: Enum.map(@pages, & &1.key)
end
