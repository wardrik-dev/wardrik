defmodule Wardrik.ToolTest do
  use ExUnit.Case, async: true

  alias Wardrik.Tool

  setup do
    %{
      tool: Tool.new!(name: "echo", description: "echo", run: fn _args, _context -> {:ok, ""} end)
    }
  end

  test "keeps private data under the key of the package that owns it", %{tool: tool} do
    tool = Tool.put_private(tool, MyPackage, %{gated: true})

    assert %{gated: true} = Tool.get_private(tool, MyPackage)
    assert :none = Tool.get_private(tool, OtherPackage, :none)
  end

  test "update_private/4 sets the default first, then updates", %{tool: tool} do
    tool = Tool.update_private(tool, MyPackage, 1, &(&1 + 1))
    assert 1 = Tool.get_private(tool, MyPackage)

    tool = Tool.update_private(tool, MyPackage, 1, &(&1 + 1))
    assert 2 = Tool.get_private(tool, MyPackage)
  end

  test "annotate/2 adds facts any package can read", %{tool: tool} do
    tool = Tool.annotate(tool, read_only: true, timeout: 50)

    assert true == Tool.annotation(tool, :read_only)
    assert 50 == Tool.annotation(tool, :timeout)
    assert nil == Tool.annotation(tool, :idempotent)
    assert false == Tool.annotation(tool, :idempotent, false)
  end

  test "new!/1 takes annotations" do
    tool =
      Tool.new!(
        name: "echo",
        description: "echo",
        run: fn _, _ -> {:ok, ""} end,
        annotations: [idempotent: true]
      )

    assert true == Tool.annotation(tool, :idempotent)
  end

  test "offers the model a schema without patterns, and still checks calls against them" do
    agent = %{"type" => "string", "pattern" => "^\\P{Cc}+$"}

    schema = %{
      "type" => "object",
      "properties" => %{
        "agent" => agent,
        "pattern" => %{"type" => "string"},
        "names" => %{"type" => "array", "items" => %{"type" => "string", "pattern" => "^a"}}
      },
      "required" => ["agent"]
    }

    tool =
      Tool.new!(
        name: "find",
        description: "find",
        schema: schema,
        run: fn args, _ -> {:ok, args} end
      )

    assert %{"agent" => %{"type" => "string"}, "pattern" => _kept, "names" => names} =
             tool.req_llm.parameter_schema["properties"]

    assert names["items"] == %{"type" => "string"}
    assert tool.schema["properties"]["agent"] == agent

    call = fn args -> %Wardrik.ToolCall{id: "1", name: "find", arguments: args} end
    assert {:ok, _args} = Tool.call([tool], call.(%{"agent" => "acme/a"}), %Wardrik.Context{})
    assert {:error, why} = Tool.call([tool], call.(%{"agent" => "a\nb"}), %Wardrik.Context{})
    assert Wardrik.Reason.message(why) =~ "The value at /agent is invalid: "
  end

  test "says in plain words which argument doesn't match, for either kind of schema" do
    describe = fn schema, args ->
      tool = Tool.new!(name: "t", description: "t", schema: schema, run: fn a, _ -> {:ok, a} end)
      call = %Wardrik.ToolCall{id: "1", name: "t", arguments: args}
      {:error, why} = Tool.call([tool], call, %Wardrik.Context{})
      Wardrik.Reason.message(why)
    end

    json = %{
      "type" => "object",
      "properties" => %{"n" => %{"type" => "integer"}},
      "required" => ["n"]
    }

    keyword = [n: [type: :integer, required: true], size: [type: {:in, ["s", "m"]}]]

    assert describe.(json, %{"n" => "x"}) ==
             "The value at /n is invalid: value is not of type integer."

    assert describe.(keyword, %{}) == "The value is invalid: property 'n' is required."

    assert describe.(keyword, %{"n" => 1, "size" => "xl"}) ==
             ~s(The value at /size is invalid: value must be one of the enum values: "s" or "m".)

    checked = [
      slug: [type: {:custom, __MODULE__, :check_slug, []}],
      opts: [type: :map, keys: [slug: [type: {:custom, __MODULE__, :check_slug, []}]]]
    ]

    assert describe.(checked, %{"slug" => "A B"}) ==
             "The value at /slug is invalid: must be lowercase letters and dashes."

    assert describe.(checked, %{"opts" => %{"slug" => "Q!"}}) ==
             "The value at /opts/slug is invalid: must be lowercase letters and dashes."
  end

  def check_slug(slug) do
    if slug =~ ~r/\A[a-z-]+\z/,
      do: {:ok, slug},
      else: {:error, "must be lowercase letters and dashes"}
  end

  test "rejects options it doesn't know" do
    assert_raise KeyError, fn ->
      Tool.new!(name: "echo", description: "echo", run: fn _, _ -> {:ok, ""} end, meta: %{})
    end
  end
end
