defmodule Wardrik.Resolved do
  @moduledoc """
  The user that an agent belongs to, and everything that the agent may use.
  `c:Wardrik.Resolver.resolve/2` returns it.

  `Wardrik.Resolver` says when Wardrik asks for it, and [Connect agents to your
  users](users-and-agents.md) shows a resolver that returns one.

      %Wardrik.Resolved{
        principal: %Wardrik.Principal{id: "user_42"},
        policy: [deny: ["shell/*"]],
        defaults: %{"model" => "anthropic:claude-haiku-4-5"},
        servers: %{"github" => "acme:github"},
        capabilities: %{"crm" => {MyApp.CRM, team: "acme"}},
        notify: %{
          "ops" => "ops",
          "alerts" => {Wardrik.Notify.Webhook, url: "https://hooks.acme.test", secret: secret}
        },
        channels: %{"slack" => "T0123"},
        workspaces: %{"agt_runbooks" => :read},
        knowledge: ["acme"]
      }

  An agent reaches nothing that isn't named here.

  ## Fields

    * `:principal` - the user it works for. When a trigger asks, tools get this user's credentials.
      When a user asks, tools get the credentials of the user who asked. `nil` for no user.
    * `:policy` - a policy, its rules, or a list. Checked between Wardrik's and the agent's own.
    * `:policies` - named policies its definition may use, beside Wardrik's.
    * `:defaults` - what its definition gets where it says nothing.
    * `:middleware` - `{module, opts}` entries that run after Wardrik's.
    * `:servers` - MCP servers by the name its `tools` use, to the `Wardrik.MCP` name.
    * `:capabilities` - tools by the name its `tools` use, to a `Wardrik.Capability` module or
      `{module, opts}`, beside Wardrik's `:capabilities`. A name must differ from theirs.
    * `:notify` - targets by the name its `notify` uses, to a `:notify` target or `{module, opts}`.
    * `:channels` - the workspace each channel posts its notices in, by channel name.
    * `:workspaces` - other agents' workspaces it may mount, `:read` or `:write`.
    * `:knowledge` - the owners whose shared knowledge it gets. See `Wardrik.Workspace.Knowledge`.
  """

  defstruct principal: nil,
            policy: nil,
            policies: %{},
            defaults: %{},
            middleware: [],
            servers: %{},
            capabilities: %{},
            notify: %{},
            channels: %{},
            workspaces: %{},
            knowledge: []

  @type t() :: %__MODULE__{
          principal: Wardrik.Principal.t() | nil,
          policy: Wardrik.Policy.t() | keyword() | map() | [Wardrik.Policy.t() | map()] | nil,
          policies: %{optional(String.t()) => Wardrik.Policy.t() | keyword() | map()},
          defaults: map(),
          middleware: [Wardrik.Context.entry()],
          servers: %{optional(String.t()) => String.t()},
          capabilities: %{optional(String.t()) => Wardrik.Context.entry()},
          notify: notify(),
          channels: %{optional(String.t()) => String.t()},
          workspaces: %{optional(String.t()) => :read | :write},
          knowledge: [String.t()]
        }

  @typedoc "Notify targets by the name an agent's definition uses."
  @type notify() :: %{optional(String.t()) => notify_target()}

  @typedoc "The name of a target in Wardrik's `:notify`, or a target of your app's own."
  @type notify_target() :: String.t() | {module(), keyword()}
end
