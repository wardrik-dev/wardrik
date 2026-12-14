defmodule WardrikDaemon.DocsTest do
  use ExUnit.Case, async: true

  import WardrikDaemon.Test

  alias Wardrik.Error
  alias WardrikDaemon.Docs

  defp build_stubbed_docs do
    url = "http://docs.test/#{System.unique_integer([:positive])}.json"
    %Docs{url: url, req_options: [plug: {Req.Test, __MODULE__}]}
  end

  test "finds the pages that match best, and reads one" do
    docs = docs()

    assert {:ok, %{"pages" => [%{"title" => "Triggers", "url" => url} = found | _rest]}} =
             Docs.search(docs, "What are triggers?")

    assert Map.keys(found) == ["description", "title", "url"]
    assert {:ok, %{"pages" => []}} = Docs.search(docs, "zebra")

    assert {:ok, %{"title" => "Triggers", "markdown" => "A trigger starts a run." <> _rest}} =
             Docs.read(docs, url)

    trimmed = String.trim_trailing(url, "/")
    assert {:ok, %{"title" => "Triggers"}} = Docs.read(docs, trimmed)
    assert {:error, %Error{type: :not_found}} = Docs.read(docs, "https://nowhere/")
  end

  test "keeps using the pages it has when they stop loading" do
    docs = build_stubbed_docs()
    Req.Test.stub(__MODULE__, &WardrikDaemon.Test.DocsSite.call/1)
    assert {:ok, %{"pages" => [_triggers | _rest]}} = Docs.search(docs, "triggers")

    Req.Test.stub(__MODULE__, &Plug.Conn.send_resp(&1, 500, "down"))
    {_at, pages} = :persistent_term.get({Docs, docs.url})
    :persistent_term.put({Docs, docs.url}, {0, pages})

    assert {:ok, %{"pages" => [%{"title" => "Agent files"} | _rest]}} =
             Docs.search(docs, "edit an agent file")
  end

  test "says where else to look when the pages never loaded" do
    Req.Test.stub(__MODULE__, &Plug.Conn.send_resp(&1, 500, "down"))

    docs = build_stubbed_docs()

    assert {:error, %Error{type: :unavailable, message: message}} =
             Docs.search(docs, "triggers")

    assert message =~ "https://docs.wardrik.tech"
  end
end
