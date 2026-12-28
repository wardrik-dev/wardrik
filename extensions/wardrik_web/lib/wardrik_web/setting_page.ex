defmodule WardrikWeb.SettingPage do
  @moduledoc false

  # The dashboard's settings pages, in navigation order. Each is on when the router's `:settings`
  # names a module for its key. `named` is what the page calls an item's name, and `copies` is
  # whether a read-only item can be saved as a new one.

  @enforce_keys [:key, :path, :label, :group, :lead, :behaviour, :live]
  defstruct [
    :key,
    :path,
    :label,
    :group,
    :lead,
    :behaviour,
    :live,
    noun: nil,
    named: "name",
    copies: true,
    prompts: %{}
  ]

  @typedoc """
  A settings page. The navigation lists the page under its `group`.

  The chat beside the page offers `prompts` before anyone writes in it. It offers the `:empty`
  prompts while the page lists no items, the `:open` prompts while an item is open, and the `:any`
  prompts otherwise. The Workflows page offers the `:failed` prompts while a failed run is open.
  """
  @type t() :: %__MODULE__{
          key: atom(),
          path: String.t(),
          label: String.t(),
          group: String.t(),
          lead: String.t(),
          behaviour: module(),
          live: module(),
          noun: String.t() | nil,
          named: String.t(),
          copies: boolean(),
          prompts: %{optional(:empty | :open | :failed | :any) => [String.t()]}
        }

  @work "Work"
  @tools "For agents"
  @developers "For developers"
  @rules "Rules and keys"
  @advanced "Advanced"

  @pages [
    %{
      key: :workflows,
      path: "workflows",
      label: "Workflows",
      group: @work,
      behaviour: WardrikWeb.Workflows,
      live: WardrikWeb.WorkflowsLive,
      prompts: %{
        empty: [
          "Make a workflow that triages, fixes and reviews an issue",
          "What is a workflow for?"
        ],
        open: ["Explain this workflow", "Add a review step that sends work back"],
        failed: ["Why did this run fail?", "Fix the workflow so this run passes"],
        any: ["Make a workflow", "What is a workflow for?"]
      },
      lead:
        "A workflow runs jobs in a fixed order. Each job has steps that ask agents or run commands. A job can send its work back to an earlier job, and can run once for each combination of a matrix."
    },
    %{
      key: :knowledge,
      path: "knowledge",
      label: "Knowledge",
      group: @tools,
      behaviour: WardrikWeb.Knowledge,
      live: WardrikWeb.KnowledgeLive,
      prompts: %{any: ["What do my agents know?", "Write an AGENTS.md for my agents"]},
      lead:
        "What every agent should know. Agents read AGENTS.md before every turn, so keep it short: how you write, and what needs approval. They search the other files when they need them."
    },
    %{
      key: :connections,
      path: "connections",
      label: "Connections",
      group: @tools,
      behaviour: WardrikWeb.Connections,
      live: WardrikWeb.ConnectionsLive,
      prompts: %{
        any: ["Which accounts should I connect?", "What can agents do with my accounts?"]
      },
      lead:
        "Your accounts on other services, such as Google or GitHub. When you connect an account, agents can call that service as you."
    },
    %{
      key: :servers,
      path: "servers",
      label: "MCP servers",
      group: @developers,
      noun: "server",
      behaviour: WardrikWeb.Settings,
      live: WardrikWeb.SettingsLive,
      prompts: %{
        empty: ["Add an MCP server from its URL", "Which servers would help my agents?"],
        open: ["Explain these settings", "Let agents use only some of its tools"],
        any: ["Add an MCP server from its URL"]
      },
      lead:
        "MCP servers that agents can use. To give an agent a server's tools, add name/* to the agent's tools."
    },
    %{
      key: :apis,
      path: "apis",
      label: "APIs",
      group: @developers,
      noun: "API",
      behaviour: WardrikWeb.Settings,
      live: WardrikWeb.SettingsLive,
      prompts: %{
        empty: ["Add an API from its OpenAPI URL", "What can agents do with an API?"],
        open: ["Explain these settings", "Let agents use only some of its operations"],
        any: ["Add an API from its OpenAPI URL"]
      },
      lead:
        "HTTP APIs that agents call, from an OpenAPI or Discovery description at a URL. Each of the API's operations is a tool. To give an agent an API, add the API's name to the agent's tools."
    },
    %{
      key: :computers,
      path: "computers",
      label: "Computers",
      group: @tools,
      noun: "computer",
      behaviour: WardrikWeb.Settings,
      live: WardrikWeb.SettingsLive,
      prompts: %{
        empty: ["Add a computer for coding agents", "What is a computer for?"],
        open: ["Explain these settings", "Give an agent this computer"],
        any: ["Give an agent a computer", "Add a computer"]
      },
      lead:
        "Computers that agents work in, to run commands, write code and serve apps. To give an agent a computer, add the computer's name to the agent's tools."
    },
    %{
      key: :channels,
      path: "channels",
      label: "Channels",
      group: @tools,
      noun: "channel",
      behaviour: WardrikWeb.Settings,
      live: WardrikWeb.SettingsLive,
      prompts: %{
        empty: ["Connect a Slack app", "What is a channel for?"],
        open: ["Explain these settings"],
        any: ["Connect a Slack app"]
      },
      lead:
        "Chat apps, such as Slack apps, that people reach agents through. An org's serves its agents, and the deployment's serves every org's. Seal its secrets first, and give their names. To make one available to an agent, add its name to the agent's channels."
    },
    %{
      key: :policies,
      path: "policies",
      label: "Policies",
      group: @rules,
      behaviour: WardrikWeb.Policies,
      live: WardrikWeb.PoliciesLive,
      prompts: %{any: ["Explain these policies", "Make agents ask before they send email"]},
      lead:
        "Policies decide which tool calls run, which need a person's approval, and which are refused. An agent uses a policy when its definition sets policy to the policy's name."
    },
    %{
      key: :secrets,
      path: "secrets",
      label: "Secrets",
      group: @rules,
      noun: "secret",
      behaviour: WardrikWeb.Settings,
      live: WardrikWeb.SettingsLive,
      prompts: %{
        empty: ["How do I add an API key?"],
        open: ["What uses this secret?"],
        any: ["How do I add an API key?"]
      },
      lead:
        "Secrets, such as API keys, that agents and MCP servers use. Their values are never shown."
    },
    %{
      key: :oauth_apps,
      path: "oauth",
      label: "OAuth apps",
      group: @developers,
      noun: "OAuth app",
      behaviour: WardrikWeb.Settings,
      live: WardrikWeb.SettingsLive,
      prompts: %{
        empty: ["Add an OAuth app for Google", "Add an OAuth app for GitHub"],
        open: ["Explain these settings", "Which scopes does it need?"],
        any: ["Add an OAuth app"]
      },
      lead:
        "OAuth apps that people use to connect their accounts, such as Google or GitHub. Agents then call the service as the person who connected."
    },
    %{
      key: :notify_targets,
      path: "notify",
      label: "Notify targets",
      group: @developers,
      noun: "notify target",
      behaviour: WardrikWeb.Settings,
      live: WardrikWeb.SettingsLive,
      prompts: %{
        empty: ["Send notices to a webhook", "What is a notify target for?"],
        open: ["Explain these settings"],
        any: ["Send notices to a webhook"]
      },
      lead:
        "Webhooks that get a notice when an agent parks, fails or finishes. An agent sends to a target when its definition sets notify to the target's name."
    },
    %{
      key: :prices,
      path: "prices",
      label: "Model prices",
      group: @advanced,
      noun: "price",
      named: "model",
      copies: false,
      behaviour: WardrikWeb.Settings,
      live: WardrikWeb.SettingsLive,
      prompts: %{
        empty: ["Add a price for a model the catalog lacks"],
        open: ["Explain this price"],
        any: ["Add a price for a model"]
      },
      lead:
        "What models cost, for models that the catalog has no price for, such as a coding plan's. Name a model by its provider and model, such as zai_coding_plan:glm-5.3-flash. A new price applies from each agent's next turn, and costs already recorded don't change."
    }
  ]

  @doc "Returns every settings page."
  @spec all() :: [t()]
  def all, do: Enum.map(@pages, &struct!(__MODULE__, &1))

  @doc "Returns the settings pages that the navigation lists under `group`."
  @spec list_group(String.t()) :: [t()]
  def list_group(group), do: Enum.filter(all(), &(&1.group == group))

  @doc "Returns the settings page for `key`."
  @spec fetch!(atom()) :: t()
  def fetch!(key),
    do: Enum.find(all(), &(&1.key == key)) || raise(ArgumentError, "no page #{key}")

  @doc "Returns the keys the router's `:settings` takes."
  @spec keys() :: [atom()]
  def keys, do: Enum.map(@pages, & &1.key)
end
