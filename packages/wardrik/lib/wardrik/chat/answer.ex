defmodule Wardrik.Chat.Answer do
  @moduledoc """
  A member's answer to a call the agent waits on. Adapters pass it to `Wardrik.Chat.decide/2`
  when a button is pressed.

  [Approvals](approvals.md) introduces calls that wait, and [Chat apps](chat.md) introduces chat
  apps.

      %Wardrik.Chat.Answer{
        member: member,
        agent: "agt_01JF8X5RQ2",
        conversation: "slack.T0123.C024BE91L.1696.1234",
        interrupt: "int_1",
        decision: {:approve, "Looks fine."}
      }

    * `:member` - the `Wardrik.Chat.Member` who answered.
    * `:agent` - the agent's ID, from the `Wardrik.Chat.Waiting` on the button.
    * `:conversation` - the conversation's ID, from the same. `nil` for the agent's own.
    * `:interrupt` - the interrupt's ID.
    * `:asked_by` - the ID of who asked for the turn. Optional.
    * `:decision` - `{:approve, note}` or `{:deny, reason}`. Either may be `nil`.
    * `:phrase` - what the member typed for a call that asks for a phrase. The interrupt's
      `phrase` names the phrase to type. Optional. An approval of such a call without the phrase
      is refused, and `Wardrik.Chat.decide/2` returns the message that gives the phrase.
  """

  @enforce_keys [:member, :agent, :interrupt, :decision]
  defstruct [:member, :agent, :conversation, :interrupt, :asked_by, :decision, :phrase]

  @type t() :: %__MODULE__{
          member: Wardrik.Chat.Member.t(),
          agent: String.t(),
          conversation: String.t() | nil,
          interrupt: String.t(),
          asked_by: String.t() | nil,
          decision: {:approve | :deny, String.t() | nil},
          phrase: String.t() | nil
        }
end
