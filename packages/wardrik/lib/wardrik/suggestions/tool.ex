defmodule Wardrik.Suggestions.Tool do
  @moduledoc """
  Gives an agent the tool `suggest`, which makes a suggestion to the person or org that the agent
  works for. See `Wardrik.Suggestions`.

  An agent gets it when its definition lists it in `tools`: see [Define agents](definitions.md).

    * A suggestion names what the agent would set up, and why: a title, a reason with the evidence,
      and steps. Each step is an operation and its input, such as `workflows.put` with a workflow.
    * The agent's principal owns the suggestion. Accepting it runs the steps as whoever accepts it.
    * A step that names no operation, or whose input doesn't match the operation's schema, is
      refused with the operation's input schema, so the model can fix the step.
    * A suggestion that the person declined can't be made again under its name.

  Every agent with a principal gets this capability.
  """

  @behaviour Wardrik.Capability

  alias Wardrik.Error
  alias Wardrik.Operations.Suggestions
  alias Wardrik.Tool

  @description """
  Suggest a way to help that is beyond your job, such as a new worker or workflow, to the person \
  you work for. They accept or decline it. When they accept, its steps run as them. Make a \
  suggestion only with evidence from your own work, and never suggest a declined name again.\
  """

  @schema %{
    "type" => "object",
    "additionalProperties" => false,
    "required" => ["name", "title", "reason", "steps"],
    "properties" => %{
      "name" => %{
        "type" => "string",
        "pattern" => "^[a-z0-9][a-z0-9-]{0,63}$",
        "description" =>
          "A short name for the idea, in lowercase words joined by dashes. " <>
            "Suggest it again under the same name to update it."
      },
      "title" => %{"type" => "string", "description" => "The idea in one plain sentence."},
      "reason" => %{
        "type" => "string",
        "description" => "Why it would help, with the evidence from your work."
      },
      "steps" => %{
        "type" => "array",
        "minItems" => 1,
        "description" => "What accepting it runs, in order.",
        "items" => %{
          "type" => "object",
          "additionalProperties" => false,
          "required" => ["operation", "input"],
          "properties" => %{
            "operation" => %{
              "type" => "string",
              "description" =>
                "An operation's ID. agents.create makes a new agent, agent.define changes an " <>
                  "agent that exists, and workflows.put saves a workflow."
            },
            "input" => %{
              "type" => "object",
              "description" => "The operation's input. An owner of me is whoever you suggest to."
            }
          }
        }
      }
    }
  }

  @impl Wardrik.Capability
  def tools(%Wardrik.Context{principal: nil}, _instance), do: []

  def tools(%Wardrik.Context{}, instance) do
    [
      Tool.new!(
        name: "suggest",
        description: @description,
        schema: @schema,
        run: fn arguments, context -> suggest(instance, arguments, context) end
      )
    ]
  end

  defp suggest(instance, %{"name" => name} = arguments, context) do
    wardrik = Wardrik.Instance.fetch!(instance)
    scope = Wardrik.as(instance, context.principal, actor: {:agent, context.agent_id})
    scope = %{scope | wardrik: wardrik}

    fields =
      Map.merge(arguments, %{"owner" => context.principal.id, "made_by" => context.agent_id})

    case Suggestions.make(scope, fields) do
      {:ok, _suggestion} ->
        {:ok, "Suggested #{name}. The person sees it, and accepts or declines it."}

      {:error, %Error{message: message}} ->
        {:error, message}
    end
  end
end
