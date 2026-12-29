defmodule Wardrik.Triggers.Handoff do
  @moduledoc """
  Takes what a trigger would ask its agent, before the agent is asked. Given to `Wardrik.Triggers`
  as `:handoff` in the form `{module, opts}`, or to `Wardrik` as
  `triggers: [handoff: {module, opts}]`.

  [Triggers](triggers.md) introduces triggers.

  A host that routes an agent's asks its own way, gathering them, pacing them or holding them for
  later, answers `:asked` when it took the ask, and the agent isn't asked now. It answers `:pass`
  to let the trigger ask the agent now. Any other answer is the run's
  answer. `c:Wardrik.Triggers.Target.ask/2` lists those answers.

  A webhook's or a feed's ask has the label `"outside"`, since its prompt holds what someone outside
  wrote.

      defmodule MyApp.Handoff do
        @behaviour Wardrik.Triggers.Handoff

        @impl true
        def handoff(%Wardrik.Triggers.Target.Ask{labels: ["outside"]} = ask, _opts),
          do: MyApp.Inbox.add(ask)

        def handoff(_ask, _opts), do: :pass
      end

  When you're ready for the agent to answer, give the whole ask back to
  `Wardrik.ask_handed_off/2`. The agent gets the trigger's name and labels, the same ones it
  gets without the handoff:

      for ask <- MyApp.Inbox.take_all(), do: Wardrik.ask_handed_off(MyApp.AgentRuntime, ask)
  """

  alias Wardrik.Triggers.Target.Ask

  @callback handoff(Ask.t(), opts :: term()) ::
              :pass | :asked | :busy | :no_agent | {:error, term()}
end
