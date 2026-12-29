defmodule Wardrik.SearchTest do
  use ExUnit.Case, async: true

  alias Wardrik.Context
  alias Wardrik.Search.Request
  alias Wardrik.Tool

  defmodule Catalog do
    @behaviour Wardrik.Search

    @impl true
    def search(%{query: "refused"}, _opts), do: {:error, "The catalog is closed."}

    def search(request, test: test) do
      send(test, {:searched, request})
      {:ok, [%{"title" => "Lamp"}, %{"title" => "Desk", "price" => 90}]}
    end

    @impl true
    def check(nil, _opts), do: {:error, "The catalog needs an agent."}
    def check(_context, _opts), do: :ok
  end

  @context Context.new(agent_id: "acme/shop")

  defp build(context, opts \\ []) do
    base = [
      name: "catalog_search",
      description: "Search the products.",
      backend: {Catalog, test: self()}
    ]

    [tool] = Wardrik.Search.tools(context, Keyword.merge(base, opts))
    tool
  end

  defp read(args) do
    assert {:ok, _found} = build(@context).run.(args, @context)
    assert_received {:searched, request}
    request
  end

  test "searches with the backend under the name it was given" do
    tool = build(@context)

    assert %{name: "catalog_search", description: "Search the products."} = tool

    assert tool.run.(%{query: "lamp"}, @context) ==
             {:ok,
              %{
                "count" => 2,
                "results" => [%{"title" => "Lamp"}, %{"title" => "Desk", "price" => 90}]
              }}

    assert {:error, "The catalog is closed."} = tool.run.(%{query: "refused"}, @context)
  end

  test "ends the description with what the backend is missing" do
    assert build(nil).description == "Search the products.\nThe catalog needs an agent."
  end

  test "is outside content unless the options say otherwise" do
    tool = build(@context)
    assert Tool.annotation(tool, :open_world)
    assert Tool.annotation(tool, :labels) == ["outside"]

    own = build(@context, annotations: [open_world: false, labels: []])
    refute Tool.annotation(own, :open_world)
    assert Tool.annotation(own, :labels) == []
    assert Tool.annotation(own, :read_only)
  end

  test "gives the backend every limit, and dates in place of a period" do
    assert read(%{query: "lamp"}) ==
             %Request{
               query: "lamp",
               count: 10,
               max_tokens: 4096,
               published: nil,
               context: @context
             }

    assert %{count: 5, max_tokens: 2048, published: published} =
             read(%{
               query: "lamp",
               count: 5,
               max_tokens: 2048,
               published_between: "2025-01-01to2025-06-30"
             })

    assert published == Date.range(~D[2025-01-01], ~D[2025-06-30])

    assert %{published: %{first: first, last: last}} = read(%{query: "lamp", freshness: "pw"})
    assert Date.diff(last, first) == 7
  end

  test "refuses dates that don't read" do
    tool = build(@context)

    assert {:error, "Give freshness" <> _rest} =
             tool.run.(%{query: "q", freshness: "pd", published_between: "x"}, @context)

    for between <- ["last week", "2025-13-01to2025-14-01", "2025-06-30to2025-01-01"] do
      assert {:error, "published_between is" <> _rest} =
               tool.run.(%{query: "q", published_between: between}, @context)
    end
  end
end
