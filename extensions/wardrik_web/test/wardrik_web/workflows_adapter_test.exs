defmodule WardrikWeb.WorkflowsAdapterTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias WardrikWeb.Test.PathWorkflowOwners
  alias WardrikWeb.Test.WorkflowOwners
  alias WardrikWeb.WorkflowsAdapter

  defp build_dashboard(source) do
    {_name, _hooks, dashboard} =
      WardrikWeb.Router.__dashboard__("/ops",
        resolver: {WardrikWeb.Test.Resolver, WardrikWeb.Test.Server},
        settings: [workflows: source]
      )

    dashboard
  end

  test "wraps a module without base_url/2, logs one warning, and shows the path alone" do
    {dashboard, log} = with_log(fn -> build_dashboard({PathWorkflowOwners, [:opts]}) end)

    source = {PathWorkflowOwners, [:opts]}
    assert dashboard.settings.workflows == {WorkflowsAdapter, source}

    assert log
           |> String.split("doesn't define base_url/2")
           |> length() == 2

    assert log =~ "WardrikWeb.Test.PathWorkflowOwners"
    assert WorkflowsAdapter.owners(nil, source) == ["acme"]
    assert WorkflowsAdapter.base_url(nil, source) == ""
  end

  test "keeps a module with base_url/2 and logs nothing" do
    {dashboard, log} = with_log(fn -> build_dashboard({WorkflowOwners, []}) end)

    assert dashboard.settings.workflows == {WorkflowOwners, []}
    refute log =~ "base_url/2"
  end

  test "compiles a module that implements only owners/2 without a warning" do
    source = """
    defmodule WardrikWeb.WorkflowsAdapterTest.OwnersOnly do
      @behaviour WardrikWeb.Workflows

      @impl true
      def owners(_scope, _opts), do: ["acme"]
    end
    """

    {_modules, diagnostics} =
      Code.with_diagnostics(fn ->
        Code.compile_string(source)
      end)

    assert diagnostics == []
  end

  test "keeps a dashboard without the Workflows page" do
    {_name, _hooks, dashboard} =
      WardrikWeb.Router.__dashboard__("/ops",
        resolver: {WardrikWeb.Test.Resolver, WardrikWeb.Test.Server}
      )

    assert dashboard.settings == %{}
  end
end
