defmodule WardrikWeb.Test.Servers do
  @moduledoc "A `WardrikWeb.Settings` that keeps servers in an Agent, for tests."
  @behaviour WardrikWeb.Settings

  def start, do: Agent.start(fn -> fix() end, name: __MODULE__)
  def reset, do: Agent.update(__MODULE__, fn _items -> fix() end)

  defp fix,
    do: [
      %{
        "owner" => "acme",
        "name" => "github",
        "url" => "https://gh.test/mcp",
        "source" => "config"
      },
      %{
        "owner" => "acme",
        "name" => "crm",
        "url" => "https://crm.test/mcp",
        "tools" => ["a", "b"]
      },
      %{"owner" => "deployment", "name" => "search", "url" => nil}
    ]

  @impl true
  def owners(_scope, _opts), do: ["acme", "ana", "deployment"]

  @impl true
  def list(_scope, owner, _opts) do
    items = Agent.get(__MODULE__, & &1)
    {:ok, Enum.filter(items, &(&1["owner"] in [owner, "deployment"]))}
  end

  @impl true
  def columns(_opts), do: [{"URL", "url"}, {"Tools", "tools"}, {"Headers", "headers"}]

  @impl true
  def save_tool(_opts), do: "server_save"

  @impl true
  def schema(_opts),
    do: %{
      "type" => "object",
      "required" => ["name"],
      "properties" => %{
        "name" => %{"type" => "string"},
        "url" => %{"type" => "string"},
        "token" => %{"type" => "string", "writeOnly" => true}
      },
      "examples" => [
        %{"name" => "tracker", "url" => "https://tracker.test/mcp"},
        %{"url" => "https://unnamed.test/mcp"}
      ]
    }

  @impl true
  def test_label(_opts), do: "Test"

  @impl true
  def test(_scope, _owner, "search", _opts), do: {:error, "search didn't answer."}
  def test(_scope, _owner, name, _opts), do: {:ok, "#{name} answers."}

  @impl true
  def put(_scope, _owner, %{"name" => "bad"}, _opts), do: {:error, "That name is taken."}

  def put(_scope, owner, input, _opts) do
    item = Map.merge(%{"owner" => owner}, Map.delete(input, "token"))

    kept = fn items ->
      Enum.reject(items, &(&1["owner"] == owner and &1["name"] == item["name"]))
    end

    Agent.update(__MODULE__, &(kept.(&1) ++ [item]))
    {:ok, item}
  end

  @impl true
  def remove(_scope, _owner, "github", _opts),
    do: {:error, Wardrik.Error.new(:forbidden, "It's in config.yaml.")}

  def remove(_scope, owner, name, _opts) do
    Agent.update(
      __MODULE__,
      &Enum.reject(&1, fn item -> item["owner"] == owner and item["name"] == name end)
    )

    :ok
  end
end

defmodule WardrikWeb.Test.Secrets do
  @moduledoc "A `WardrikWeb.Settings` with one secret and a common field list, for tests."
  @behaviour WardrikWeb.Settings

  @impl true
  def owners(_scope, _opts), do: ["acme"]

  @impl true
  def list(_scope, _owner, _opts), do: {:ok, [%{"name" => "API_KEY", "purpose" => "api_key"}]}

  @impl true
  def columns(_opts), do: [{"Purpose", "purpose"}]

  @impl true
  def schema(_opts),
    do: %{
      "type" => "object",
      "required" => ["name", "value"],
      "properties" => %{
        "name" => %{"type" => "string"},
        "purpose" => %{"enum" => ["api_key", "header"]},
        "value" => %{"type" => "string", "writeOnly" => true}
      }
    }

  @impl true
  def common(_opts), do: ~w(name purpose value)

  @impl true
  def put(_scope, _owner, input, _opts), do: {:ok, Map.delete(input, "value")}

  @impl true
  def remove(_scope, _owner, _name, _opts), do: :ok
end

defmodule WardrikWeb.Test.Connections do
  @moduledoc "A `WardrikWeb.Connections` that keeps connections in an Agent, for tests."
  @behaviour WardrikWeb.Connections

  def start, do: Agent.start(fn -> fix() end, name: __MODULE__)
  def reset, do: Agent.update(__MODULE__, fn _connections -> fix() end)

  def handle_connect(provider),
    do: Agent.update(__MODULE__, &Map.put(&1, provider, %{"connected" => true}))

  defp fix,
    do: %{
      "google" => %{"connected" => true},
      "github" => %{},
      "slack" => %{"signing_in" => true},
      "linear" => %{}
    }

  @impl true
  def list(_scope, _opts) do
    connections = Agent.get(__MODULE__, & &1)

    {:ok,
     for({provider, state} <- Enum.sort(connections), do: Map.put(state, "provider", provider))}
  end

  @impl true
  def connect(_scope, "google", _opts), do: {:ok, %{"provider" => "google", "connected" => true}}

  def connect(_scope, "github", _opts),
    do:
      {:ok,
       %{
         "provider" => "github",
         "authorization" => %{"url" => "https://github.test/device", "code" => "ABCD-1234"}
       }}

  def connect(_scope, "linear", _opts),
    do:
      {:ok, %{"provider" => "linear", "authorization" => %{"url" => "https://linear.test/auth"}}}

  def connect(_scope, provider, _opts), do: {:error, "#{provider} isn't set up."}

  @impl true
  def pair(_scope, "linear", "GOOD", _opts), do: handle_connect("linear")

  def pair(_scope, _provider, _code, _opts),
    do: {:error, Wardrik.Error.new(:invalid_request, "Wrong code.")}

  @impl true
  def disconnect(_scope, "slack", _opts), do: {:error, "Slack can't be disconnected."}

  def disconnect(_scope, provider, _opts),
    do: Agent.update(__MODULE__, &Map.put(&1, provider, %{}))
end

defmodule WardrikWeb.Test.PolicyOwners do
  @moduledoc false
  @behaviour WardrikWeb.Policies

  @impl true
  def owners(_scope, _opts), do: ["acme", "deployment"]
end

defmodule WardrikWeb.Test.WorkflowOwners do
  @moduledoc false
  @behaviour WardrikWeb.Workflows

  @impl true
  def owners(_scope, _opts), do: ["acme", "deployment"]

  @impl true
  def base_url(_scope, _opts), do: "https://agents.acme.example"
end

defmodule WardrikWeb.Test.KnowledgeOwners do
  @moduledoc false
  @behaviour WardrikWeb.Knowledge

  @impl true
  def owners(_scope, _opts), do: ["acme", "globex"]
end

defmodule WardrikWeb.Test.PathWorkflowOwners do
  @moduledoc false

  def owners(_scope, _opts), do: ["acme"]
end
