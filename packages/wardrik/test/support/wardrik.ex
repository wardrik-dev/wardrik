defmodule Wardrik.Test.Wardrik do
  @moduledoc "Starts a Wardrik over an ETS store for a test, and runs its operations."

  import ExUnit.Assertions
  import ExUnit.Callbacks, only: [start_supervised!: 1]

  alias Wardrik.Principal

  def start_wardrik(context) do
    {fake, endpoints} = Wardrik.Test.Model.start()
    store_name = :"store #{context.test}"
    store = Wardrik.Test.Store.new(store_name)

    wardrik =
      Wardrik.new(
        authorizer: {Wardrik.Test.Allow, []},
        resolver: {Wardrik.Test.Owned, :"wardrik #{context.test}"},
        name: :"wardrik #{context.test}",
        store: store,
        deployment: "test",
        endpoints: endpoints
      )

    start_supervised!({Wardrik.Store, store})
    start_supervised!({Wardrik, wardrik})

    %{wardrik: wardrik, store: store, fake: fake}
  end

  def maria, do: %Principal{id: "acme/@maria", attributes: %{name: "Maria"}}

  @doc """
  Seals `value` as `owner`'s secret `name`, for `kind`, as a host does, and reconnects the
  owner's servers whose headers read it.
  """
  def seal(wardrik, {owner, name}, value, kind \\ :secret) do
    wardrik = Wardrik.Instance.fetch!(wardrik)
    secret = %Wardrik.Vault.Secret{principal: %Principal{id: owner}, name: name, value: value}
    vault = Wardrik.vault(wardrik)
    {:ok, _vsn} = Wardrik.Vault.put(vault, secret, kind: kind)
    mcp = Wardrik.mcp(wardrik)
    :ok = Wardrik.MCP.reconnect(mcp, owner: owner, secret: name)
  end

  @doc "Removes `owner`'s secret `name`, as a host does, and reconnects the servers that read it."
  def unseal(wardrik, {owner, name}) do
    wardrik = Wardrik.Instance.fetch!(wardrik)
    vault = Wardrik.vault(wardrik)
    :ok = Wardrik.Vault.delete(vault, %Principal{id: owner}, name)
    mcp = Wardrik.mcp(wardrik)
    :ok = Wardrik.MCP.reconnect(mcp, owner: owner, secret: name)
  end

  @doc "Returns `owner`'s secret `name`, unsealed."
  def unseal_secret(wardrik, {owner, name}) do
    wardrik
    |> Wardrik.Instance.fetch!()
    |> Wardrik.vault()
    |> Wardrik.Vault.fetch(%Principal{id: owner}, name)
  end

  def owner(wardrik), do: Wardrik.as(wardrik, maria())

  @roles %{
    reader: ~w(agent.read agent.events mcp_server.read notify_target.read),
    messenger: ~w(agent.ask agent.cancel agent.clear),
    approver: ~w(agent.decide),
    worker: ~w(agent.serve),
    definer:
      ~w(agent.define agent.trigger_set agent.trigger_remove agent.trigger_pause agent.trigger_resume agent.instructions_set agent.context_set agent.notify_set agent.describe agent.spawn agent.stop agent.forget mcp_server.add notify_target.add)
  }

  @doc """
  Returns `principal`'s scope, which `Wardrik.Test.Allow` lets take the actions of `:roles` on
  what `:owners` own, or with `:agents_of`, on those owners' agents alone, as a host's authorizer
  might. It's refused anything else they own, and finds nothing of anyone else's.
  """
  def build_limited_scope(wardrik, principal, opts) do
    roles = Keyword.fetch!(opts, :roles)
    actions = Enum.flat_map(roles, &Map.fetch!(@roles, &1))
    reach = Keyword.take(opts, [:owners, :agents_of])
    Wardrik.as(wardrik, principal, context: %{decide: &decide(&1, actions, reach)})
  end

  defp decide(%{action: action, resource: resource}, actions, reach) do
    cond do
      not reaches?(reach, resource) -> {:error, :not_found}
      action in actions -> :ok
      true -> {:error, :forbidden}
    end
  end

  defp reaches?([agents_of: owners], {:agent, _id} = resource),
    do: find_owner(resource) in owners

  defp reaches?([agents_of: _owners], _resource), do: false
  defp reaches?([owners: owners], resource), do: find_owner(resource) in owners

  defp find_owner({:owner, owner}), do: owner
  defp find_owner({:deployment, _name}), do: "deployment"

  defp find_owner({:agent, id}), do: Wardrik.Test.Directory.owner(id)

  @doc """
  Starts the agent `id` with the test tools, or with `:conversation`, one of its conversations.
  `:capabilities` adds to the test tools.
  """
  def start_agent(wardrik, id, opts \\ []) do
    {:ok, agent} =
      Wardrik.start_agent(
        wardrik,
        [
          agent_id: id,
          model: "anthropic:claude-haiku-4-5",
          middleware: [Wardrik.Test.Approval]
        ] ++ Keyword.update(opts, :capabilities, [Wardrik.Test.Tools], &[Wardrik.Test.Tools | &1])
      )

    agent
  end

  @doc "Runs `id`, and checks what it answers against the operation's output schema."
  def run!(scope, id, input) do
    scope
    |> Wardrik.run(id, input)
    |> check_output(id)
  end

  @doc """
  Asks an agent that sleeps soon after it wakes. An agent can fall asleep before it takes the message.
  The message is then sent again with the same id, as the error says to.
  """
  def ask!(scope, input) do
    input = Map.put_new_lazy(input, "id", fn -> "msg_#{System.unique_integer([:positive])}" end)

    case Wardrik.run(scope, "agent.ask", input) do
      {:error, %Wardrik.Error{type: :unavailable}} -> ask!(scope, input)
      result -> check_output(result, "agent.ask")
    end
  end

  defp check_output(result, id) do
    assert {:ok, output} = result

    case WardrikProtocol.operation(id).output do
      nil ->
        assert output == nil

      schema ->
        assert {:ok, _output} = JSV.validate(output, JSV.build!(schema)), inspect(output)
    end

    output
  end

  def assert_refused(scope, id, input) do
    assert {:error, %Wardrik.Error{type: type}} = Wardrik.run(scope, id, input)
    type
  end

  def until(type) do
    receive do
      {Wardrik.EventLog, _log, %{"type" => ^type} = event} -> event
      {Wardrik.EventLog, _log, _event} -> until(type)
    after
      5_000 -> flunk("No #{type} came.")
    end
  end
end
