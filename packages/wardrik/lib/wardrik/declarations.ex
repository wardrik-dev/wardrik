defmodule Wardrik.Declarations do
  @moduledoc """
  Loads agents from somewhere other than your code's calls to `Wardrik.Agent.define/3`, such as files in
  your repository.

  With it, a change to an agent goes through a pull request, in the same way as a change to code. Your
  module reads the files and returns the agents. Wardrik defines them when it starts, and
  `Wardrik.Agent.define/3` can't change them. [Define agents](definitions.md) introduces definitions.

      Wardrik.start_link(name: MyApp.AgentRuntime, declarations: {MyApp.AgentFiles, dir: "agents"})

    * The API can't change or forget a declared agent. Only the declarations define the agent,
      in a scope whose actor is `{:declaration, name}`, for example
      `{:declaration, "agents/triage.md"}`. The audit lists that actor in `assumed_by`.
    * The API can still send the agent messages and change its triggers. The agent can change its
      own triggers with `self_schedule`. The declarations set the agent's triggers again when they
      define it.
    * `Wardrik.Deployment.reload/2` reloads declarations first.
  """

  alias Wardrik.Error
  alias Wardrik.Scope

  @doc "Returns whether `agent_id` is declared."
  @callback declared?(config :: term(), agent_id :: String.t()) :: boolean()

  @doc "Defines the declared agents again. Returns a line for each failure."
  @callback reload(config :: term()) :: [String.t()]

  @doc "Returns whether `agent_id` is declared."
  @spec declared?(Wardrik.t(), String.t()) :: boolean()
  def declared?(%Wardrik{declarations: nil}, _agent_id), do: false

  def declared?(%Wardrik{declarations: {module, config}}, agent_id),
    do: module.declared?(config, agent_id)

  @doc """
  Returns `:ok` if `scope` may change or forget the agent `agent_id`. Returns a conflict error if
  the agent is declared and `scope` doesn't act as a declaration.
  """
  @spec check_changeable(Scope.t(), String.t()) :: :ok | {:error, Error.t()}
  def check_changeable(%Scope{actor: {:declaration, _name}}, _agent_id), do: :ok

  def check_changeable(%Scope{wardrik: wardrik}, agent_id) do
    if declared?(wardrik, agent_id),
      do:
        {:error,
         Error.new(
           :conflict,
           "You can't change or forget #{agent_id} through the API, because a file declares it. Edit the file and reload, or delete the file and reload to remove the agent."
         )},
      else: :ok
  end

  @doc "Reloads the declarations, if any. Returns a line for each failure."
  @spec reload(Wardrik.t()) :: [String.t()]
  def reload(%Wardrik{declarations: nil}), do: []
  def reload(%Wardrik{declarations: {module, config}}), do: module.reload(config)
end
