defmodule Wardrik.Scope do
  @moduledoc """
  The user that an operation runs for. Every operation takes one first, so Wardrik always knows
  who is asking. It's like the `current_user` that a controller passes to the rest of a web app.

  `Wardrik.as/2` makes one from a user's ID. [Your first
  agent](https://hexdocs.pm/wardrik/getting-started.html) uses a first one, and [Connect agents to
  your users](https://hexdocs.pm/wardrik/users-and-agents.html) shows how the scope decides which
  agents a user can reach.

      # user_42
      scope = MyApp.AgentRuntime.as("user_42")

      # user_42's agent, through its own tools
      scope = MyApp.AgentRuntime.as("user_42", actor: {:agent, "agt_1"})

  Your app's `Wardrik.Authorizer` decides what each scope may do.

  ## Fields

    * `:server` - the `Wardrik.Server` that runs its operations.
    * `:wardrik` - which Wardrik, by name.
    * `:principal` - the `Wardrik.Principal` it runs for.
    * `:actor` - who acts for the principal, or `nil`: `{:agent, id}`, `{:channel, name}`,
      `{:app, token_id}`, or `{:declaration, name}` for an agent file. See `Wardrik.Declarations`.
    * `:context` - facts for the authorizer, such as a channel's `:asked_by`. `%{}` unless set.
      `:acts_for`, a person's ID, lets the scope read and write that person's private
      conversations, and makes a conversation it starts private to them. Only your code sets it.
      See `Wardrik.Operations.Privacy`.
    * `:policy` - in an agent's scope, the policy every agent it defines is held to.
    * `:labels` - in an agent's scope, the labels of what its run has read.
    * `:operation` - the operation running, while one runs.
  """

  alias Wardrik.Principal

  @enforce_keys [:server, :wardrik, :principal]
  defstruct [:server, :wardrik, :principal, :actor, :operation, :policy, context: %{}, labels: []]

  @typedoc "Who acts for the principal in the form `{kind, id}`, or `nil`."
  @type actor() :: {atom(), String.t()} | nil

  @type t() :: %__MODULE__{
          server: module(),
          wardrik: atom() | struct(),
          principal: Principal.t(),
          actor: actor(),
          context: map(),
          operation: WardrikProtocol.operation() | nil,
          policy: String.t() | map() | nil,
          labels: [String.t()]
        }

  @doc """
  Returns a scope run by `server`.

      Wardrik.Scope.new(Wardrik,
        wardrik: MyApp.AgentRuntime,
        principal: "user_42",
        actor: {:channel, "slack"},
        context: %{asked_by: "user_7"}
      )

  `:principal` is a `Wardrik.Principal` or its ID.
  """
  @spec new(module(),
          wardrik: atom() | struct(),
          principal: Principal.t() | String.t(),
          actor: actor(),
          context: map()
        ) :: t()
  def new(server, args) do
    args = Keyword.validate!(args, [:wardrik, :principal, actor: nil, context: %{}])

    %__MODULE__{
      server: server,
      wardrik: Keyword.fetch!(args, :wardrik),
      principal: principal(Keyword.fetch!(args, :principal)),
      actor: args[:actor],
      context: args[:context]
    }
  end

  @doc "Runs operation `id` with `input` through the scope's server."
  @spec run(t(), String.t(), map()) :: {:ok, term()} | {:error, Wardrik.Error.t()}
  def run(%__MODULE__{server: server} = scope, id, input),
    do: server.run(%Wardrik.Server.Request{scope: scope, operation: id, input: input})

  @doc "Streams operation `id` with `input` through the scope's server."
  @spec stream(t(), String.t(), map()) :: {:ok, Enumerable.t()} | {:error, Wardrik.Error.t()}
  def stream(%__MODULE__{server: server} = scope, id, input),
    do: server.stream(%Wardrik.Server.Request{scope: scope, operation: id, input: input})

  defp principal(%Principal{} = principal), do: principal
  defp principal(id) when is_binary(id), do: %Principal{id: id}
end
