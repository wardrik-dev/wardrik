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

The `:principal` is the user that the agent belongs to.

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

A tool's second argument is its context. `Wardrik.Context.acting_for/1` reads the user from the
context, so a tool can look up that user's data:

```elixir
Wardrik.Tool.new!(
  name: "list_orders",
  description: "Lists the customer's orders.",
  schema: [],
  run: fn _args, context ->
    user = Wardrik.Context.acting_for(context)
    {:ok, MyApp.Orders.list_for_user(user.id)}
  end
)
```

Don't make the user's ID an argument of the tool. The model writes the arguments, and a message can
persuade a model to send another user's ID.

## When someone else asks

Usually, the user who asks an agent is the user it belongs to. Suppose your authorizer also lets
Maria's teammate Jon ask her assistant a question:

| | Comes from |
| --- | --- |
| Whether Jon may ask | The authorizer |
| The agent's rules and MCP servers | The resolver, which returns Maria's |
| The orders and connected accounts that tools use | Jon, because he asked |

When a schedule asks the assistant, no user is asking, so tools use Maria's orders and accounts.

Users who share a conversation can read what the agent already said in it. To keep each user's
messages apart, give each user a [conversation](definitions.md#conversations) of their own.

## Next

You have an agent that is safe to give to users. Choose what to add:

- [Talk to agents](talking.md) streams answers to a page.
- [Policies](policies.md) sets spending limits and rules for each tool.
- [MCP servers](servers.md) and [Credentials](credentials.md) connect agents to other services.
- [Who may do what](access.md) lists every action that an authorizer decides.
- [Run Wardrik](running-wardrik.md) covers stores, clusters and limits.
