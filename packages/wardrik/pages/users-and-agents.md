# Connect agents to your users

Your app has users, and some rules about what each user can see. Two modules bring those rules to
agents:

| Module | The question it answers | In a web app, this is |
| --- | --- | --- |
| The resolver | Whose agent is this? | Loading a record's owner, then their team and plan |
| The authorizer | May this user do this? | The permission check before a controller action |

So far the built-in modules answered these questions with "nobody" and "yes". This guide replaces both,
and gives each user an assistant of their own. It continues from
[Add agents to your app](add-to-your-app.md).

## Save who owns each agent

Keep a row for each agent in your database, with the user it belongs to:

```elixir
defmodule MyApp.Assistant do
  use Ecto.Schema

  # The agent's ID, such as "assistant-42".
  @primary_key {:id, :string, autogenerate: false}
  schema "assistants" do
    field :user_id, :integer
  end
end
```

## The resolver assigns an agent to a user

A web request has a session, and the session says who is signed in. An agent has no session. It may
run at 9:00 on a schedule, when nobody is signed in. So before an agent works, Wardrik asks your
resolver whose agent it is:

```elixir
defmodule MyApp.AgentOwners do
  @behaviour Wardrik.Resolver

  # request.agent is the agent's ID, such as "assistant-42".
  @impl true
  def resolve(request, _opts) do
    case MyApp.Repo.get(MyApp.Assistant, request.agent) do
      nil ->
        {:error, Wardrik.Error.new(:not_found, "There's no assistant #{request.agent}.")}

      assistant ->
        user = Wardrik.principal(to_string(assistant.user_id))
        {:ok, %Wardrik.Resolved{principal: user}}
    end
  end
end
```

The `:principal` is the user that the agent works for. The agent's tools get it, and an agent can use
only that user's connected accounts, such as their GitHub sign-in.

`Wardrik.Resolved` has more fields, for what depends on the user:

- `:policy` holds the agent to rules, such as a lower spending limit for users on a free plan.
- `:servers` gives the agent MCP servers, such as the ones that the user's team connected.

## The authorizer checks what a user may do

Wardrik calls your authorizer before every operation, such as when a user asks an agent a question or
approves a call:

```elixir
defmodule MyApp.AgentPermissions do
  @behaviour Wardrik.Authorizer

  # When Maria, user 42, asks her assistant a question, the request holds:
  #
  #   request.principal.id  "42"
  #   request.action        "agent.ask"
  #   request.resource      {:agent, "assistant-42"}
  @impl true
  def authorize(%{resource: {:agent, id}} = request, _opts) do
    assistant = MyApp.Repo.get(MyApp.Assistant, id)

    if assistant && to_string(assistant.user_id) == request.principal.id,
      do: :ok,
      else: {:error, :not_found}
  end

  # Everything else, such as reading the audit, is for operators.
  def authorize(_request, _opts), do: {:error, :forbidden}
end
```

Return `:not_found` when the user shouldn't learn that the agent exists, and `:forbidden` when they can
see it but may not do this.

## Use them

Name both modules in `config/runtime.exs`, in place of the built-in ones:

```elixir
config :my_app, MyApp.AgentRuntime,
  authorizer: {MyApp.AgentPermissions, []},
  resolver: {MyApp.AgentOwners, []},
  capabilities: [orders: MyApp.OrderTools],
  store: {Wardrik.Store.EKV, data_dir: "/var/lib/my_app/agents"}
```

Save the row before you define the agent, because Wardrik asks both modules about the agent as you
define it:

```elixir
defmodule MyApp.Assistants do
  @moduledoc "Each user's assistant."

  def create(user) do
    MyApp.Repo.insert!(%MyApp.Assistant{id: agent_id(user), user_id: user.id})

    Wardrik.Agent.define(scope(user), agent_id(user),
      model: "anthropic:claude-haiku-4-5",
      instructions: "You answer questions about the customer's orders. Be brief.",
      tools: ["orders"]
    )
  end

  def ask(user, question), do: Wardrik.Agent.reply(scope(user), agent_id(user), question)

  defp agent_id(user), do: "assistant-#{user.id}"
  defp scope(user), do: Wardrik.as(MyApp.AgentRuntime, to_string(user.id))
end
```

If Maria is user 42 and Jon is user 7, Jon can't reach Maria's assistant:

```elixir
jon = Wardrik.as(MyApp.AgentRuntime, "7")

Wardrik.Agent.read(jon, "assistant-42")
#=> {:error, %Wardrik.Error{type: :not_found, message: "There's no agent assistant-42."}}
```

## Give tools the user's own data

A tool's second argument is its context, and `context.principal` is the user from your resolver. Use
the principal to look up data, and never an ID that the model sends, because a message can persuade a
model to send another user's ID:

```elixir
Wardrik.Tool.new!(
  name: "list_orders",
  description: "Lists the customer's orders.",
  schema: [],
  run: fn _args, context -> {:ok, MyApp.Orders.list_for_user(context.principal.id)} end
)
```

## Who asks and who the agent works for

These are usually the same user, but they don't have to be. Suppose your authorizer lets Maria's
teammate Jon ask her assistant a question:

- Jon is the user in the scope. The authorizer decides whether he may ask.
- Maria is the user from the resolver. The assistant still uses her orders and her accounts.

If you let users share an agent, everyone who can ask it can learn what it can read.

## Next

You have an agent that is safe to give to users. Choose what to add:

- [Talk to agents](talking.md) streams answers to a page.
- [Policies](policies.md) sets spending limits and rules for each tool.
- [MCP servers](servers.md) and [Credentials](credentials.md) connect agents to other services.
- [Who may do what](access.md) lists every action that an authorizer decides.
- [Run Wardrik](running-wardrik.md) covers stores, clusters and limits.
