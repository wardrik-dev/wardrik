defmodule Wardrik.AgentDirectory do
  @moduledoc """
  Finds the agent that a workflow's step names, when agents have names of their own in your app.

  A [workflow](workflows.md) is a list of jobs whose steps ask agents. Each of those steps says
  which agent to ask with `agent:`, such as `agent: triager`. Without a directory, that name must
  be the agent's ID. Give Wardrik a directory when each user or team names its own agents, so that
  "triager" means one agent for one team and another agent for the next.

      Wardrik.start_link(name: MyApp.AgentRuntime, directory: {MyApp.AgentNames, []})

      defmodule MyApp.AgentNames do
        @behaviour Wardrik.AgentDirectory

        @impl true
        def find(%Wardrik.AgentDirectory.Request{owner: owner, name: name}, _opts) do
          case MyApp.Repo.get_by(MyApp.Agent, owner: owner, name: name) do
            nil -> :error
            agent -> {:ok, agent.id}
          end
        end
      end

  The request's `name` is the step's `agent:`, and its `owner` is the workflow's owner, such as the
  team that saved the workflow. `Wardrik.Workflow.Ask` describes the step, and `Wardrik.Workflows`
  saves workflows.
  """

  alias Wardrik.AgentDirectory.Request

  @doc "Returns the ID of the agent the request names, or `:error` if there's none."
  @callback find(Request.t(), opts :: term()) :: {:ok, String.t()} | :error

  @doc "Returns the ID that the directory finds for the agent the request names."
  @spec find(Wardrik.t(), Request.t()) :: {:ok, String.t()} | :error
  def find(%Wardrik{directory: nil}, %Request{name: name}), do: {:ok, name}

  def find(%Wardrik{directory: {module, opts}}, %Request{} = request),
    do: module.find(request, opts)
end
