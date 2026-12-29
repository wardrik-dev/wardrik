defmodule Wardrik.Authorizer do
  @moduledoc """
  Checks whether a user of your app may do something to an agent, such as ask it a question, read
  its conversations or approve a refund that it wants to make.

  It's the same check that your web app already makes. Before a controller shows an invoice, your app
  checks that the signed-in user may see that invoice. Before Wardrik does anything with an agent, it
  calls your authorizer, which makes that check for the agent. If you keep these rules in one module,
  such as a policy module or a `can?/3` function, your authorizer calls it.

  For example, Maria has a support agent, and Jon works in another team. When Jon asks Maria's agent a
  question, Wardrik calls your authorizer with this request, and your app decides:

      %Wardrik.Authorizer.Request{
        principal: %Wardrik.Principal{id: "jon"},
        action: "agent.ask",
        resource: {:agent, "maria-support"}
      }

  This authorizer lets the members of an agent's team use the agent, and hides the agent from everyone
  else:

      defmodule MyApp.Authorizer do
        @behaviour Wardrik.Authorizer

        @impl true
        def authorize(%{actor: {:agent, _id}, action: "agent.forget"}, _opts),
          do: {:error, :forbidden}

        def authorize(%{action: "agent." <> _verb, resource: {:agent, id}} = request, _opts) do
          if MyApp.Agents.member?(id, request.principal.id),
            do: :ok,
            else: {:error, :not_found}
        end

        def authorize(_request, _opts), do: {:error, :forbidden}
      end

  `c:authorize/2` gets a `Wardrik.Authorizer.Request`, and returns:

    * `:ok` - allowed.
    * `{:error, :not_found}` - the principal can't see the resource.
    * `{:error, :forbidden}` - they see it, but may not take the action.

  Wardrik calls the authorizer wherever the operation comes from: your own code, an HTTP request, a
  member of a chat app, or an agent that acts for its user. So you write each rule once.

  While you try Wardrik, use `Wardrik.Authorizer.AllowAll`, which allows everything.

  ## Related concepts

    * `Wardrik.Scope` carries the user who asks. Your code makes one with `Wardrik.as/2`.
    * `Wardrik.Resolver` assigns an agent to a user. The authorizer decides who may use the agent.
    * `Wardrik.Policy` decides what the agent itself may do with its tools, such as which refunds need
      an approval. The authorizer decides who may give that approval.

  [Connect agents to your users](users-and-agents.md) builds an authorizer step by step, and [Who may
  do what](access.md) covers sharing and roles.

  ## Many agents at once

  Operations over many agents make one request per agent, and pass them to `c:authorize_many/2`
  together.
  """

  alias Wardrik.Authorizer.Request
  alias Wardrik.Scope

  @doc "Decides the request."
  @callback authorize(Request.t(), opts :: term()) :: :ok | {:error, :forbidden | :not_found}

  @doc """
  Decides each of `requests`. Returns the decisions in the same order.

  Optional. Without it, Wardrik calls `c:authorize/2` for each request. Implement it when one read
  finds what many requests need, such as the owners of a list of agents.
  """
  @callback authorize_many([Request.t()], opts :: term()) :: [
              :ok | {:error, :forbidden | :not_found}
            ]

  @optional_callbacks authorize_many: 2

  @doc """
  Asks the authorizer whether `scope` may take `:action` on `:resource`.

      Wardrik.Authorizer.authorize(scope, action: "agent.ask", resource: {:agent, id})

  `:context` is merged over the scope's.
  """
  @spec authorize(Scope.t(), keyword()) :: :ok | {:error, :forbidden | :not_found}
  def authorize(%Scope{wardrik: %{authorizer: {module, opts}}} = scope, fields) do
    scope
    |> build_request(fields)
    |> module.authorize(opts)
  end

  def authorize(%Scope{wardrik: instance} = scope, fields),
    do: authorize(%{scope | wardrik: Wardrik.Instance.fetch!(instance)}, fields)

  @doc """
  Decides each `{scope, fields}` pair with `authorize/2`. Returns the decisions in the
  same order. Every scope belongs to the same instance.

      Wardrik.Authorizer.authorize_many([
        {ana, action: "agent.serve", resource: {:agent, id}},
        {ben, action: "agent.serve", resource: {:agent, id}}
      ])

  The authorizer gets the requests together in `c:authorize_many/2`, so it can read what they
  need at once, however many scopes there are.
  """
  @spec authorize_many([{Scope.t(), keyword()}]) :: [:ok | {:error, :forbidden | :not_found}]
  def authorize_many([]), do: []

  def authorize_many([{%Scope{wardrik: %{authorizer: {module, opts}}}, _fields} | _rest] = pairs) do
    requests = Enum.map(pairs, fn {scope, fields} -> build_request(scope, fields) end)
    decide(module, requests, opts)
  end

  def authorize_many([{%Scope{wardrik: instance}, _fields} | _rest] = pairs) do
    wardrik = Wardrik.Instance.fetch!(instance)

    pairs
    |> Enum.map(fn {scope, fields} -> {%{scope | wardrik: wardrik}, fields} end)
    |> authorize_many()
  end

  defp build_request(scope, fields) do
    {context, fields} = Keyword.pop(fields, :context, %{})

    struct!(
      Request,
      [
        principal: scope.principal,
        actor: scope.actor,
        scope: scope,
        context: Map.merge(scope.context, context)
      ] ++ fields
    )
  end

  @doc "Returns whether the operation running in `scope` may act on `resource`."
  @spec allows?(Scope.t(), Request.resource()) :: boolean()
  def allows?(%Scope{operation: %{action: action}} = scope, resource),
    do: authorize(scope, action: action, resource: resource) == :ok

  @doc "Returns those of `resources` that the operation running in `scope` may act on."
  @spec filter_allowed(Scope.t(), [Request.resource()]) :: [Request.resource()]
  def filter_allowed(%Scope{operation: %{action: action}} = scope, resources),
    do: filter_allowed(scope, resources, action)

  @doc "Returns those of `resources` that `scope` may take `action` on."
  @spec filter_allowed(Scope.t(), [Request.resource()], String.t()) :: [Request.resource()]
  def filter_allowed(_scope, [], _action), do: []

  def filter_allowed(%Scope{wardrik: %{authorizer: {module, opts}}} = scope, resources, action) do
    requests = Enum.map(resources, &build_request(scope, action: action, resource: &1))
    decisions = decide(module, requests, opts)
    for {resource, :ok} <- Enum.zip(resources, decisions), do: resource
  end

  def filter_allowed(%Scope{wardrik: instance} = scope, resources, action),
    do: filter_allowed(%{scope | wardrik: Wardrik.Instance.fetch!(instance)}, resources, action)

  defp decide(module, requests, opts) do
    if Code.ensure_loaded?(module) and function_exported?(module, :authorize_many, 2),
      do: module.authorize_many(requests, opts),
      else: Enum.map(requests, &module.authorize(&1, opts))
  end
end
