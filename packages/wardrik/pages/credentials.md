# Credentials and sign-ins

A tool that acts for a person needs their token, such as their GitHub sign-in. Wardrik keeps tokens
sealed, and gives a tool the token of one person:

- When a person asks the agent, the tool gets the token of the person who asked.
- When a trigger asks the agent, the tool gets the token of the agent's user, which your resolver
  returns.

If that person has no token, the call waits until they sign in.

## Setup

Nothing here calls a model. `"Iv1.your-client-id"` stands for your GitHub OAuth app.

```elixir
Mix.install([{:wardrik, "~> 0.1.0"}])

# Maria owns every agent here. Your app looks up the owner. See Wardrik.Resolver.
defmodule MyApp.AgentOwners do
  @behaviour Wardrik.Resolver

  @impl true
  def resolve(_request, _opts), do: {:ok, %Wardrik.Resolved{principal: Wardrik.principal("maria")}}
end

# Gives everyone the same GitHub app.
defmodule MyApp.OAuthApps do
  @behaviour Wardrik.OAuth.Resolver

  @impl true
  def provider(%{name: "github"}, _opts) do
    {:ok,
     Wardrik.OAuth.Provider.new("github",
       key: "github",
       authorization_endpoint: "https://github.com/login/oauth/authorize",
       token_endpoint: "https://github.com/login/oauth/access_token",
       client_id: "Iv1.your-client-id",
       client_secret: System.get_env("GITHUB_CLIENT_SECRET"),
       scopes: ~w(repo)
     )}
  end

  def provider(_request, _opts), do: {:error, :not_found}
end

{:ok, _} =
  Wardrik.start_link(
    name: MyApp.AgentRuntime,
    authorizer: {Wardrik.Authorizer.AllowAll, []},
    resolver: {MyApp.AgentOwners, []},
    vault_keys: [Wardrik.Vault.generate_key()],
    oauth: [page: "https://agents.example.com/oauth", resolver: {MyApp.OAuthApps, []}]
  )
```

## Vault keys

`:vault_keys` seals every secret. Make one with `Wardrik.Vault.generate_key/0`, and keep it out of your
code:

```elixir
config :my_app, MyApp.AgentRuntime, vault_keys: [System.fetch_env!("WARDRIK_KEY")]
```

- The first key seals. Any key unseals.
- To rotate, put the new key first, and keep the old one until nothing needs it.

## Secrets

Wardrik's vault is `MyApp.AgentRuntime.Vault`. Seal a secret for a person, for one purpose:

```elixir
{:ok, _vsn} =
  Wardrik.Vault.put(
    MyApp.AgentRuntime.Vault,
    %Wardrik.Vault.Secret{principal: Wardrik.principal("maria"), name: "crm-key", value: "crm_..."},
    kind: :header
  )
```

- An agent's tools read only the secrets of the person who asked. When a trigger asks, they read the
  secrets of the agent's user.
- A secret is read only for its kind. See `t:Wardrik.Vault.kind/0`.
- To keep secrets elsewhere, set `credentials: {MyApp.Tokens, opts}`, a `Wardrik.Credentials`.

## API keys

Code asks the `:key_source`, a `Wardrik.Keys`, for a key by name, such as `ZAI_API_KEY`:

```elixir
Wardrik.key_name("zai_coding_plan:glm-5.1")
#=> "ZAI_API_KEY"
```

Set `key_source: {MyApp.Keys, []}`. Without it, code finds its own in the environment.

## Secrets in config

An option that holds a secret takes `{:secret, name}`, a secret sealed for the deployment:

```elixir
{:ok, _vsn} =
  Wardrik.Vault.put(
    MyApp.AgentRuntime.Vault,
    %Wardrik.Vault.Secret{principal: Wardrik.Vault.deployment(), name: "HOOK_SECRET", value: "s3cret"}
  )
```

```elixir
config :my_app, MyApp.AgentRuntime,
  notify: [targets: [audit: {Wardrik.Notify.Webhook, url: url, secret: {:secret, "HOOK_SECRET"}}]],
  mcp: [
    linear: [
      transport:
        {:streamable_http, url: url, headers: %{"authorization" => {:secret, "LINEAR_TOKEN"}}}
    ]
  ]
```

- Channels and notify targets read theirs each time they're used.
- MCP servers read theirs as each connection starts. After changing one, call
  `Wardrik.MCP.reconnect/2`.
- A header takes the whole sealed secret, such as `"Bearer lin_api_..."`, or a list such as
  `["Bearer ", {:secret, "LINEAR_TOKEN"}]`.
- A secret sealed nowhere is `nil`, and logged. An MCP server waits until it's sealed.

## Sign-ins

When a tool needs an account the person hasn't connected, its call waits on a sign-in.
`Wardrik.Agent.authorization/2` returns the link. Once the person signs in, every call waiting on
it carries on.

```elixir
# Connect an account before any agent asks
Wardrik.sign_in(MyApp.AgentRuntime, "github", Wardrik.principal("maria"))
#=> {:ok, %{url: "https://github.com/login/oauth/authorize?..."}}

Wardrik.signing_in?(MyApp.AgentRuntime, "github", Wardrik.principal("maria"))
#=> true
```

- A device sign-in also gives the `code` to enter at `url`.
- Each provider your resolver gives is named after the credential it grants, here `"github"`.
- The resolver runs at each sign-in and refresh, so a new client secret needs no restart.
- An account is the person's who signed in. Only the OAuth app that issued it renews it.
- When you delete an OAuth app, call `Wardrik.forget_client/2` with its key.

## A credential broker

A broker is a service you run that gives credentials in place of the vault:

```elixir
config :my_app, MyApp.AgentRuntime,
  broker: [
    url: "https://broker.internal/credentials",
    secret: {:secret, "BROKER_SECRET"},
    credentials: ["gmail"]
  ]
```

- Wardrik asks the broker for each credential in `credentials`. The vault gives the rest.
- The broker answers with a token, a link to sign in at, or an error.
- The broker can also say where to connect: a URL and headers for an MCP server, which Wardrik
  hands tools as a `Wardrik.Credentials.Endpoint`. A server whose broker always gives a URL
  leaves out its own.
- The broker reports a credential granted or revoked with `Wardrik.Hook.broker/2`, or over HTTP at
  `POST /v1/broker`.
- See `Wardrik.Credentials.Broker` for the requests and answers.

## Sign-in pages

Sign-ins come back to `page`. Mount the pages there, with a function that returns who is at the
browser:

```elixir
Wardrik.sign_in_pages(MyApp.AgentRuntime, {MyApp.Session, :principal, []})
#=> {Wardrik.OAuth.Plug, %{oauth: MyApp.AgentRuntime.OAuth, ...}}

# In a Phoenix router
forward "/oauth", Wardrik.OAuth.Plug,
  oauth: MyApp.AgentRuntime.OAuth,
  principal: {MyApp.Session, :principal, []}
```

A sign-in finishes only for the person who started it. See
`Wardrik.OAuth` for device sign-ins and renewal.

- `/callback` finishes a browser sign-in. Register it as each OAuth app's redirect URI.
- `/device/:id` shows a device sign-in's code.
- `/client` serves Wardrik's own client ID document.

## The vault and OAuth on their own

`Wardrik.Vault` and `Wardrik.OAuth` run without Wardrik, for `WardrikCore` agents:

```elixir
children = [
  {Wardrik.Store, store},
  {Wardrik.Vault, name: MyApp.Vault, store: store, keys: keys, grants: {Wardrik.OAuth, MyApp.OAuth}},
  {Wardrik.OAuth,
   name: MyApp.OAuth,
   vault: MyApp.Vault,
   store: store,
   page: "https://agents.example.com/oauth",
   resolver: {MyApp.OAuthApps, []}}
]

{:ok, _vsn} =
  Wardrik.Vault.put(MyApp.Vault, %Wardrik.Vault.Secret{principal: jon, name: "github", value: "ghp_..."})

Wardrik.Vault.fetch(MyApp.Vault, jon, "github")
#=> {:ok, "ghp_..."}

WardrikCore.start_agent(
  agent_id: "digest",
  model: "anthropic:claude-haiku-4-5",
  principal: jon,
  credentials: {Wardrik.Vault, MyApp.Vault}
)
```

- Values are sealed with AES-256-GCM. Names aren't: anyone with the store can read names and
  whose they are.
- Without `:grants`, the vault holds secrets only. With `Wardrik.OAuth`, it refreshes tokens and
  starts sign-ins.
- A missing credential parks the tool call with a `Wardrik.Credentials.Authorization` that holds the
  sign-in link. Set `:on_granted` to carry on the calls waiting once someone signs in. Wardrik
  sets it for you.
- A sign-in expires after 15 minutes. Asking again while one is open returns the same link.
- See `Wardrik.OAuth.Provider` and `Wardrik.OAuth.start_link/1` for every option.

## Next

[Chat apps](chat.md) lets people talk to agents in Slack and other chat apps.
