defmodule WardrikWeb.Test.Deployment do
  @moduledoc "A `WardrikWeb.Deployment` of a daemon that misses a secret, for tests."
  @behaviour WardrikWeb.Deployment

  @gateway %{
    "type" => "object",
    "properties" => %{
      "max_concurrency" => %{
        "type" => "object",
        "additionalProperties" => %{"type" => "integer"}
      },
      "limits" => %{
        "type" => "object",
        "additionalProperties" => %{
          "type" => "object",
          "properties" => %{"requests_per_minute" => %{"type" => "integer"}}
        }
      }
    }
  }

  @schema %{
    "type" => "object",
    "properties" => %{
      "retention" => %{"type" => "integer"},
      "models" => %{"type" => "object", "properties" => %{"gateway" => @gateway}},
      "agents" => %{
        "type" => "object",
        "properties" => %{"max_per_node" => %{"type" => "integer"}}
      },
      "defaults" => %{
        "type" => "object",
        "properties" => %{"tools" => %{"type" => "array", "items" => %{"type" => "string"}}}
      }
    }
  }

  @secret %{
    "name" => "BRAVE_API_KEY",
    "purpose" => "api_key",
    "uses" => ["agent finder's web_search"],
    "ask" => "A Brave Search API key.",
    "restart" => true
  }

  @impl true
  def run(%{principal: %{id: "stranger"}}, _id, _input, _opts),
    do: {:error, Wardrik.Error.new(:forbidden, "Not yours.")}

  def run(_scope, "health.check", _input, _opts) do
    checks = [
      %{"status" => "ok", "name" => "config", "found" => "config.yaml reads"},
      %{"status" => "fail", "name" => "mcp notes", "found" => "doesn't answer"}
    ]

    {:ok, %{"checks" => checks, "missing" => [@secret]}}
  end

  def run(_scope, "config.read", _input, _opts), do: {:ok, settings(%{"retention" => 7})}

  def run(_scope, "config.save", %{"retention" => 0}, _opts),
    do: {:error, Wardrik.Error.new(:invalid_request, "Keep events for a day or more.")}

  def run(_scope, "config.save", settings, _opts), do: {:ok, settings(settings)}

  defp settings(saved),
    do: %{
      "saved" => saved,
      "config" => %{
        "agents" => %{"max_per_node" => 200},
        "defaults" => %{"tools" => ["servers/*", "assistant"]},
        "models" => %{"gateway" => %{"max_concurrency" => %{"local:small" => 2}}}
      },
      "schema" => @schema
    }
end
