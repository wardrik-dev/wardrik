defmodule Wardrik.Operations.Dispatch do
  @moduledoc false

  alias Wardrik.Authorizer
  alias Wardrik.Catalog
  alias Wardrik.Error
  alias Wardrik.Instance
  alias Wardrik.Operations.Privacy
  alias Wardrik.Operations.Running
  alias Wardrik.Scope

  @described %{
    "secret" => "secrets",
    "provider" => "OAuth apps",
    "mcp_server" => "MCP servers",
    "notify_target" => "notify targets",
    "policy" => "policies",
    "knowledge" => "knowledge",
    "workflow" => "workflows",
    "suggestion" => "suggestions"
  }
  @held Map.keys(@described)

  @doc "Runs the operation `id` in `scope`, with its handler."
  @spec run(Scope.t(), String.t(), map()) :: {:ok, term()} | {:error, Error.t()}
  def run(scope, id, input), do: handle_run(scope, id, input, :handlers)

  @doc "Streams the operation `id` in `scope`, or returns `not_supported`."
  @spec stream(Scope.t(), String.t(), map()) :: {:ok, Enumerable.t()} | {:error, Error.t()}
  def stream(scope, id, input), do: handle_run(scope, id, input, :streams)

  @doc """
  Checks that the operation `id` would run in `scope` with `input`, without running it: that it
  exists, that `input` matches its schema, and that the scope may run it. Returns the input that the
  operation takes.
  """
  @spec check(Scope.t(), String.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def check(%Scope{wardrik: instance} = scope, id, input) do
    scope = %{scope | wardrik: Instance.fetch!(instance)}

    with {:ok, _operation, input} <- prepare(scope, Catalog.new(), id, input),
         do: {:ok, input}
  end

  @doc "Checks that the operation `id` exists and that `input` matches its schema."
  @spec validate(String.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def validate(id, input) do
    with {:ok, _operation, root} <- operation(Catalog.new(), id),
         do: validate_input(input, root)
  end

  defp handle_run(%Scope{wardrik: instance} = scope, id, input, kind) do
    catalog = Catalog.new()
    scope = %{scope | wardrik: Instance.fetch!(instance)}

    with {:ok, operation, input} <- prepare(scope, catalog, id, input),
         {:ok, handler} <- handler(catalog, kind, id) do
      handler.(%{scope | operation: operation}, input)
    end
  end

  defp prepare(scope, catalog, id, input) do
    with {:ok, operation, root} <- operation(catalog, id),
         {:ok, input} <- validate_input(input, root),
         input = Wardrik.name_owner(scope, input),
         :ok <- authorize(scope, operation, input),
         :ok <- check_private(scope, operation, {id, input}),
         do: {:ok, operation, input}
  end

  defp operation(catalog, id) do
    case Catalog.fetch(catalog, id) do
      {:ok, {operation, root}} -> {:ok, operation, root}
      :error -> {:error, Error.new(:not_found, "There's no operation #{id}.")}
    end
  end

  defp handler(catalog, kind, id) do
    handlers = Map.fetch!(catalog, kind)

    case Map.fetch(handlers, id) do
      {:ok, handler} -> {:ok, handler}
      :error -> {:error, Error.new(:not_supported, "#{id} can't be streamed.")}
    end
  end

  defp validate_input(input, root) do
    case JSV.validate(input, root) do
      {:ok, input} -> {:ok, input}
      {:error, error} -> {:error, Error.new(:invalid_request, Exception.message(error))}
    end
  end

  defp authorize(
         %Scope{wardrik: wardrik} = scope,
         %{subject: "agent", action: action},
         %{"agent" => id, "conversation" => _conversation} = input
       ) do
    key = Running.key(input)
    context = Privacy.context(wardrik, key)

    refuse(
      Authorizer.authorize(scope, action: action, resource: {:agent, id}, context: context),
      "agent #{id}"
    )
  end

  defp authorize(scope, %{subject: "agent", action: action}, %{"agent" => id}) do
    refuse(
      Authorizer.authorize(scope, action: action, resource: {:agent, id}),
      "agent #{id}"
    )
  end

  defp authorize(
         %Scope{wardrik: wardrik} = scope,
         %{subject: "deployment", action: action},
         _input
       ),
       do:
         refuse(
           Authorizer.authorize(scope,
             action: action,
             resource: {:deployment, wardrik.deployment}
           ),
           "deployment"
         )

  # What an owner holds is authorized on the owner, under the caller's name for the owner. Wardrik
  # never reads it: the authorizer decides who may act for it.
  defp authorize(scope, %{subject: kind, action: action}, %{"owner" => owner})
       when kind in @held do
    resource = {String.to_existing_atom(kind), owner}

    refuse(
      Authorizer.authorize(scope, action: action, resource: resource),
      "#{Map.fetch!(@described, kind)} of #{owner}"
    )
  end

  # A principal's connections are their own.
  defp authorize(scope, %{subject: "connection", action: action}, _input) do
    resource = {:connection, scope.principal.id}
    refuse(Authorizer.authorize(scope, action: action, resource: resource), "connections")
  end

  defp authorize(_scope, %{subject: "agents"}, _input), do: :ok
  defp authorize(_scope, %{subject: "hook"}, _input), do: :ok
  defp authorize(_scope, %{subject: "channel"}, _input), do: :ok

  defp check_private(
         scope,
         %{subject: "agent"},
         {id, %{"conversation" => _conversation} = input}
       ),
       do: Privacy.check(scope, id, Running.key(input))

  defp check_private(_scope, _operation, _call), do: :ok

  defp refuse(:ok, _what), do: :ok

  defp refuse({:error, :not_found}, what),
    do: {:error, Error.new(:not_found, "There's no #{what}.")}

  defp refuse({:error, :forbidden}, what),
    do: {:error, Error.new(:forbidden, "You may not do this to the #{what}.")}
end
