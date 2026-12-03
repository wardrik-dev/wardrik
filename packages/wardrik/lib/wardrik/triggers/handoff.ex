defmodule Wardrik.Triggers.Handoff do
  @moduledoc """
  Takes what a trigger would ask its agent, before the agent is asked. Given to `Wardrik.Triggers`
  as `:handoff`, as `{module, opts}`, or to `Wardrik` as `triggers: [handoff: {module, opts}]`.

  A host that routes an agent's asks its own way, gathering them, pacing them or holding them for
  later, answers `:asked` when it took the ask, and the agent isn't asked now. It answers `:pass`
  to let the trigger ask the agent as it would without a handoff. Any other answer is the run's,
  as `c:Wardrik.Triggers.Target.ask/2`'s is.

  A webhook's or a feed's ask has the label `"outside"`, since its prompt holds what someone outside
  wrote.

      defmodule MyApp.Handoff do
        @behaviour Wardrik.Triggers.Handoff

        @impl true
        def handoff(%Wardrik.Triggers.Target.Ask{labels: ["outside"]} = ask, _opts),
          do: MyApp.Inbox.add(ask.agent, ask.trigger, ask.prompt)

        def handoff(_ask, _opts), do: :pass
      end
  """

  alias Wardrik.Triggers.Target.Ask

  @callback handoff(Ask.t(), opts :: term()) ::
              :pass | :asked | :busy | :no_agent | {:error, term()}
end
