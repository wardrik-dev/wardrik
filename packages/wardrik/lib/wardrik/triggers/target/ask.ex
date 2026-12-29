defmodule Wardrik.Triggers.Target.Ask do
  @moduledoc """
  A trigger's message for an agent. `c:Wardrik.Triggers.Target.ask/2` gets it, and asks `agent`
  the `prompt` that `trigger` holds.

  [Triggers](triggers.md) introduces triggers.

      %Wardrik.Triggers.Target.Ask{
        agent: "agt_triage",
        prompt: "Write the digest.",
        trigger: "daily",
        overlap: :skip,
        labels: [],
        conversation: nil
      }

  ## Fields

    * `:agent` - the agent's ID.
    * `:prompt` - what to ask it: `:instructions`, then `:outside` where there is any.
    * `:instructions` - the trigger's own prompt.
    * `:outside` - what came from outside, a feed's new entries or a webhook request's body, or
      `nil`.
    * `:trigger` - the trigger's name.
    * `:overlap` - `:skip` to ask nothing, and answer `:busy`, while the agent is busy. `:queue`
      to ask anyway. `:settle` to cancel a turn waiting on an answer nobody gave, then ask, and
      to answer `:busy` while the agent is busy otherwise.
    * `:body` - for a webhook trigger, the request's whole body. `nil` otherwise.
    * `:labels` - `["outside"]` when the prompt holds feed entries or a webhook body. `[]`
      otherwise.
    * `:conversation` - the conversation that the trigger's `ask_in` names. A new
      conversation for each run when the trigger's `history` is `:clear`. `nil` for the agent's
      main conversation.
  """

  @enforce_keys [:agent, :prompt, :trigger]
  defstruct [
    :agent,
    :prompt,
    :trigger,
    :conversation,
    :instructions,
    :outside,
    :body,
    overlap: :skip,
    labels: []
  ]

  @type t() :: %__MODULE__{
          agent: String.t(),
          prompt: String.t(),
          instructions: String.t() | nil,
          outside: String.t() | nil,
          body: String.t() | nil,
          trigger: String.t(),
          overlap: :skip | :queue | :settle,
          labels: [String.t()],
          conversation: String.t() | nil
        }
end
