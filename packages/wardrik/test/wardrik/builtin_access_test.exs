defmodule Wardrik.BuiltinAccessTest do
  use ExUnit.Case, async: true

  alias Wardrik.Testing.Model

  defmodule Orders do
    @moduledoc "Tools that refund an order and read a credential."
    @behaviour Wardrik.Capability

    @impl true
    def tools(_context, _opts) do
      [
        Wardrik.Tool.new!(
          name: "refund_order",
          description: "Refunds an order.",
          schema: [id: [type: :string, required: true]],
          run: fn %{id: id}, _context -> {:ok, "Refunded order #{id}."} end
        ),
        Wardrik.Tool.new!(
          name: "read_token",
          description: "Reads the credential named crm.",
          schema: [],
          run: fn _args, context -> Wardrik.Credentials.fetch(context, "crm") end
        )
      ]
    end
  end

  setup context do
    model = start_supervised!({Model, []})
    name = :"wardrik #{context.test}"

    start_supervised!(
      {Wardrik,
       Wardrik.new(
         name: name,
         authorizer: {Wardrik.Authorizer.AllowAll, []},
         resolver: {Wardrik.Resolver.Nobody, []},
         capabilities: [orders: Orders],
         vault_keys: [Wardrik.Vault.generate_key()],
         endpoints: %{"test" => Model.endpoint(model)}
       )}
    )

    %{model: model, name: name, scope: Wardrik.as(name, "maria")}
  end

  test "an agent assigned to nobody answers", %{model: model, scope: scope} do
    Model.answer(model, [Model.text("Hello.")])
    {:ok, _agent} = Wardrik.Agent.define(scope, "support", model: "test")

    assert {:ok, %Wardrik.Reply{text: "Hello."}} = Wardrik.Agent.reply(scope, "support", "Hi")
  end

  test "any user may approve a call that a policy asks about", %{model: model} = context do
    Model.answer(model, [Model.calls([{"call_1", "refund_order", %{"id" => "1042"}}])])
    Model.answer(model, [Model.text("Refunded.")])

    {:ok, _agent} =
      Wardrik.Agent.define(context.scope, "support",
        model: "test",
        tools: ["orders"],
        policy: [ask: ["refund_order"]]
      )

    assert {:waiting, [refund]} = Wardrik.Agent.reply(context.scope, "support", "Refund 1042.")

    jon = Wardrik.as(context.name, "jon")
    assert {:ok, [%{decision: :approved}]} = Wardrik.Agent.approve(jon, interrupt: refund)
  end

  test "a tool gets the credential of the user who asks", %{model: model} = context do
    Model.answer(model, [Model.calls([{"call_1", "read_token", %{}}]), Model.text("Done.")])

    for user <- ["maria", "jon"] do
      secret = %Wardrik.Vault.Secret{
        principal: Wardrik.principal(user),
        name: "crm",
        value: "#{user}'s token"
      }

      {:ok, _vsn} =
        context.name
        |> Module.concat(Vault)
        |> Wardrik.Vault.put(secret)
    end

    {:ok, _agent} =
      Wardrik.Agent.define(context.scope, "support", model: "test", tools: ["orders"])

    jon = Wardrik.as(context.name, "jon")
    assert {:ok, _reply} = Wardrik.Agent.reply(jon, "support", "What's my token?")

    {:ok, page} =
      Wardrik.Agent.events(jon, "support", types: ["wardrik.tool_call.completed"])

    assert inspect(page.events) =~ "jon's token"
    refute inspect(page.events) =~ "maria's token"
  end

  test "both options stay required" do
    assert_raise NimbleOptions.ValidationError, ~r/required :resolver option/, fn ->
      Wardrik.new(name: :unset, authorizer: {Wardrik.Authorizer.AllowAll, []})
    end

    assert_raise NimbleOptions.ValidationError, ~r/required :authorizer option/, fn ->
      Wardrik.new(name: :unset, resolver: {Wardrik.Resolver.Nobody, []})
    end
  end
end
