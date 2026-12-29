defmodule Wardrik.Middleware do
  @moduledoc """
  Runs your code around every step that an agent takes: each turn, each model call and each tool call.

  It works like a plug in a web app. A plug gets a `Plug.Conn` before the controller runs, and can
  change it or stop the request. Middleware gets a `Wardrik.Context` before a step runs, and can
  change it, stop the step, or change the result after the step. A turn is all the work that an agent
  does to answer one message. [Middleware](middleware.md) has more examples.

  This middleware refuses every call to the tool `shell`:

      defmodule MyApp.NoShell do
        @behaviour Wardrik.Middleware

        @impl true
        def call(%{step: {:tool_call, %{name: "shell"}}} = context, _next, _opts),
          do: {:ok, %{context | response: {:error, "No shell."}}}

        def call(context, next, _opts), do: next.(context)
      end

  Give it to an agent as `middleware: [MyApp.NoShell]` or `[{MyApp.NoShell, opts}]`. The first runs
  outermost.

  ## Return values

    * `next.(context)` - carries on.
    * `{:ok, context}` - answers the step with `context.response`.
    * `{:park, reason, context}` - waits for `WardrikCore.resume/3`.
    * `{:error, reason}` - ends the step.

  ## Kept data

  A park reason, or a value kept with `Wardrik.Context.put_private/3`, survives a restart
  as JSON. Each one's module must be a `Wardrik.Format` with a `c:Wardrik.Format.type/0`,
  listed by `c:formats/0`. Use that module as the private key.

  A park reason is a struct with an `interrupt`, the kind of wait such as `"tool_approval"`, and
  a `message` for the person who decides, both strings. The turn fails on one without them.
  """
  alias Wardrik.Context
  @type context :: Context.t()
  @type result :: {:ok, context()} | {:error, term()} | {:park, term(), context()}
  @type next :: (context() -> result())

  @doc "Handles one step. Call `next` to carry on, or return a result to stop."
  @callback call(context, next, opts :: term()) :: result()

  @doc "The `Wardrik.Format`s of what it parks on and keeps privately."
  @callback formats() :: [module()]

  @optional_callbacks formats: 0
end
