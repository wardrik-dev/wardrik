defmodule WardrikWeb.Test.Prices do
  @moduledoc "A `WardrikWeb.Settings` for model prices, which have no owners, for tests."
  @behaviour WardrikWeb.Settings

  @impl true
  def owners(_scope, _opts), do: []

  @impl true
  def list(_scope, _owner, _opts), do: {:ok, [%{"name" => "zai:glm-5", "input" => 1.0}]}

  @impl true
  def columns(_opts), do: [{"Input", "input"}]

  @impl true
  def schema(_opts),
    do: %{
      "type" => "object",
      "required" => ["name"],
      "properties" => %{"name" => %{"type" => "string"}, "input" => %{"type" => "number"}}
    }

  @impl true
  def put(_scope, _owner, input, _opts), do: {:ok, input}

  @impl true
  def remove(_scope, _owner, _name, _opts), do: :ok
end
