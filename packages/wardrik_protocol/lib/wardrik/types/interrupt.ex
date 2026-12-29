defmodule Wardrik.Interrupt do
  @moduledoc """
  Something that an agent waits for a person to decide. Most often it's a tool call that needs
  approval, such as a refund. Use it to draw an approval request with its two buttons.

  `Wardrik.Interrupts.list/2` returns them, and `Wardrik.Agent.approve/2` or
  `Wardrik.Agent.deny/2` answers one. [Approvals](https://hexdocs.pm/wardrik/approvals.html) shows
  both.

      {:waiting, [interrupt]} = Wardrik.Agent.reply(scope, "agt_1", "Refund order 1001.")
      Wardrik.Agent.approve(scope, interrupt: interrupt)

  `reason` is `:tool_approval`, `:tool_challenge`, `:model_approval`, `:ceiling_approval`,
  `:authorization` or `:in_doubt`. A `:tool_challenge` gives the `phrase` that the person types to
  approve the call. `name` and `arguments` are the call the person decides on. `tool_call_id` is the
  call to answer. `agent` and `conversation` say where it waits. Given as `interrupt:`, it names
  them for you. From `interrupts.list`, it also has the agent's display name as `agent_name`, the ID
  of the `run` that waits, `since` when the run has waited, and who `asked`: whoever sent the message
  the run answers. `title` is the conversation's title, or `nil` for the agent's main conversation.
  """

  use Wardrik.Type,
    schema: ["defs", "$defs", "interrupt"],
    fields: [
      id: "id",
      reason:
        {"reason",
         [
           :tool_approval,
           :tool_challenge,
           :model_approval,
           :ceiling_approval,
           :authorization,
           :in_doubt
         ]},
      message: "message",
      phrase: "phrase",
      name: "name",
      arguments: "arguments",
      tool_call_id: "tool_call_id",
      labels: "labels",
      agent: nil,
      agent_name: nil,
      conversation: nil,
      title: nil,
      run: nil,
      since: nil,
      asked: nil
    ]

  @doc "Builds one from an `interrupts.list` item, with its `agent` and `conversation`."
  @spec from_listed(map()) :: t()
  def from_listed(%{"agent" => %{"id" => id} = agent, "interrupt" => interrupt} = listed) do
    %{
      from_json(interrupt)
      | agent: id,
        agent_name: agent["display_name"],
        conversation: listed["conversation"],
        title: listed["title"],
        run: listed["run"],
        since: parse_since(listed["since"]),
        asked: listed["asked"]
    }
  end

  defp parse_since(nil), do: nil

  defp parse_since(text) do
    {:ok, since, _offset} = DateTime.from_iso8601(text)
    since
  end
end
