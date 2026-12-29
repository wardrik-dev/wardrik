defmodule Wardrik.Workers.Policies do
  @moduledoc """
  A `Wardrik.Middleware` that lets the app policies that workers serve decide what a person
  sees when a policy holds a tool call for them. See "App policies" in `Wardrik.Workers`.

  `Wardrik.Workers` introduces workers, [Policies](policies.md) introduces policies, and
  [Approvals](approvals.md) shows how a held call is decided.

      middleware: [{Wardrik.Workers.Policies, :my_wardrik}, {Wardrik.Policy.Middleware, policies}]

  It runs outside `Wardrik.Policy.Middleware`. When that middleware parks a tool call on a
  `Wardrik.Policy.Ask`, it asks the app policies about the call:

    1. If no app policy changes the ask, the call waits on the policy's ask.
    2. If an app policy asks the person itself, the call waits on its
       `Wardrik.Tool.Confirmation` or `Wardrik.Tool.Challenge` instead. A person answers the
       confirmation, the challenge and the policy's ask by tool call ID.
    3. If an app policy refuses the call, the call fails with its reason.

  The second and third are recorded as decided, with the cause `:app`. A call that a policy
  allows or refuses doesn't reach an app policy.
  """
  @behaviour Wardrik.Middleware

  alias Wardrik.Context
  alias Wardrik.Policy.Ask
  alias Wardrik.Policy.Decision
  alias Wardrik.Workers

  @impl Wardrik.Middleware
  def call(%Context{step: {:tool_call, _call}} = context, next, instance) do
    context
    |> next.()
    |> check(instance)
  end

  def call(context, next, _instance), do: next.(context)

  defp check(
         {:park, %Ask{call: %{id: id} = call} = ask,
          %Context{step: {:tool_call, %{id: id}}} = context},
         instance
       ) do
    instance
    |> Workers.check(call, context)
    |> handle_check(ask, context)
  end

  defp check(result, _instance), do: result

  defp handle_check(:pass, ask, context), do: {:park, ask, context}

  defp handle_check({:park, %{message: message} = reason}, ask, context) do
    Wardrik.Policy.Middleware.record_decision(context, ask.call, %Decision{
      effect: :ask,
      cause: :app,
      message: message
    })

    {:park, reason, context}
  end

  defp handle_check({:error, reason}, ask, context) do
    Wardrik.Policy.Middleware.record_decision(context, ask.call, %Decision{
      effect: :deny,
      cause: :app,
      message: reason
    })

    Wardrik.Policy.Middleware.record_denial(context, ask.call, reason)
    {:ok, %{context | response: {:error, reason}}}
  end
end
