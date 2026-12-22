defmodule Wardrik.AgentDirectory do
  @moduledoc """
  Finds agents by the names their owners gave them, for the workflow steps that name an agent.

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

  A step's `agent:` is the agent's name, and the run's owner is the owner whose agents the
  directory looks in. Without a directory, the name is the agent's ID.
  """

  alias Wardrik.AgentDirectory.Request

  @doc "Returns the ID of the agent the request names, or `:error` if there's none."
  @callback find(Request.t(), opts :: term()) :: {:ok, String.t()} | :error

  @doc "Returns the ID of the agent the request names, as the directory finds it."
  @spec find(Wardrik.t(), Request.t()) :: {:ok, String.t()} | :error
  def find(%Wardrik{directory: nil}, %Request{name: name}), do: {:ok, name}

  def find(%Wardrik{directory: {module, opts}}, %Request{} = request),
    do: module.find(request, opts)
end
