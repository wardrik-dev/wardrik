defmodule WardrikDaemon.Packs.LocalTest do
  use ExUnit.Case, async: true

  alias WardrikDaemon.Config
  alias WardrikDaemon.Packs.Local

  @config %Config{
    harnesses: [{"claude", []}],
    checkouts: [{"acme/app", []}],
    access: %{
      roles: %{"reader" => []},
      bindings: [%{org: "acme", role: "reader", subjects: ["agent:lead", "agent:writer"]}],
      home: nil
    },
    workspace: [shared: %{"writer" => %{read: [], write: ["lead"]}}]
  }

  test "finds each setting config.yaml holds" do
    local = %{
      "harnesses" => ["claude"],
      "checkouts" => %{"acme/app" => %{"path" => "/src"}},
      "roles" => %{"reader" => %{"rules" => []}},
      "bindings" => [%{"org" => "acme", "role" => "reader", "subjects" => ["agent:lead"]}],
      "workspace" => %{"shared" => %{"agent:writer" => %{"write" => ["agent:lead"]}}}
    }

    assert Local.list_missing(local, @config) == []
  end

  test "names each setting config.yaml doesn't hold, by its path" do
    local = %{
      "harnesses" => ["codex"],
      "checkouts" => %{"acme/web" => %{}},
      "roles" => %{"writer" => %{}},
      "bindings" => [
        %{"org" => "acme", "role" => "reader", "subjects" => ["agent:editor"]},
        %{"org" => "acme"}
      ],
      "workspace" => %{"shared" => %{"agent:lead" => %{}}},
      "sandbox" => %{}
    }

    assert Local.list_missing(local, @config) == [
             "bindings.reader (acme: agent:editor)",
             "bindings. (acme: )",
             "checkouts.acme/web",
             "harnesses.codex",
             "roles.writer",
             "sandbox",
             "workspace.shared.agent:lead"
           ]
  end
end
