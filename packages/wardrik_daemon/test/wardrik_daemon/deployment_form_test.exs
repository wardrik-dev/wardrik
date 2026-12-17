defmodule WardrikDaemon.DeploymentFormTest do
  use ExUnit.Case, async: true

  alias WardrikDaemon.Operations
  alias WardrikWeb.DeploymentForm

  @settings %{
    "agents" => %{"max_per_node" => 200},
    "idle_timeout" => "infinity",
    "retention" => 7,
    "defaults" => %{"model" => "local"},
    "models" => %{
      "options" => %{"temperature" => 0.5, "reasoning_effort" => "low"},
      "gateway" => %{
        "max_per_provider" => 128,
        "max_concurrency" => %{"openai:gpt-5" => 8},
        "limits" => %{"anthropic" => %{"requests_per_minute" => 50}},
        "fallbacks" => %{"openai:gpt-5" => ["anthropic:claude-haiku-4-5", "openai:gpt-5-mini"]},
        "breaker" => %{"failures" => 3}
      },
      "endpoints" => %{
        "local" => %{"model" => "openai:gpt-5-mini", "base_url" => "http://127.0.0.1:1/v1"}
      }
    },
    "sprites" => %{"prefix" => "acme"},
    "media" => %{
      "bucket" => "acme-media",
      "endpoint" => "https://account.r2.example",
      "public_url" => "https://media.acme.test",
      "keep_days" => 7
    }
  }

  setup do
    %{form: DeploymentForm.new(Operations.get("config.save").input)}
  end

  test "reads back the settings that fill it", %{form: form} do
    params = DeploymentForm.fill(form, @settings)

    assert params["max_per_node"] == "200"
    assert params["max_concurrency"] == %{"0" => %{"model" => "openai:gpt-5", "calls" => "8"}}
    assert DeploymentForm.read(form, params) == {:ok, @settings}
  end

  test "opens media as the kind of storage it is", %{form: form} do
    settings = %{"media" => %{"url" => "https://media.acme.test/uploads"}}
    params = DeploymentForm.fill(form, settings)

    assert params["media"]["value"] == %{"url" => "https://media.acme.test/uploads"}
    assert DeploymentForm.read(form, params) == {:ok, settings}
  end

  test "leaves out the settings of empty fields", %{form: form} do
    assert DeploymentForm.read(form, %{"max_per_node" => "", "wait" => "60"}) ==
             {:ok, %{"models" => %{"gateway" => %{"wait" => 60}}}}

    assert DeploymentForm.read(form, %{}) == {:ok, %{}}
  end

  test "says which field doesn't read", %{form: form} do
    assert {:error, "max_cpu" <> _why} = DeploymentForm.read(form, %{"max_cpu" => "many"})
  end
end
