defmodule Wardrik.Server do
  @moduledoc """
  A behaviour for what runs Wardrik's operations. `Wardrik` implements it.

  `Wardrik.Agent` and the other operation modules call the server in their `Wardrik.Scope`. So
  packages call them without depending on `wardrik`. `Wardrik.Testing.Server` implements it for tests.
  """

  @doc "Runs the request's operation."
  @callback run(Wardrik.Server.Request.t()) :: {:ok, term()} | {:error, Wardrik.Error.t()}

  @doc "Runs the request's streamed operation. Streams `{event, cursor}`: kept events, then new ones."
  @callback stream(Wardrik.Server.Request.t()) ::
              {:ok, Enumerable.t()} | {:error, Wardrik.Error.t()}

  @doc """
  Sends the input to the agent and streams its answer:

    1. `{:text, chunk}`, any number of times.
    2. One of `{:done, %Wardrik.Reply{}}`, `{:waiting, interrupts}` or `{:failed, why}`.

  Raises `Wardrik.Error` if the agent can't be reached.
  """
  @callback follow(Wardrik.Server.Follow.t(), opts :: keyword()) :: Enumerable.t()

  @doc """
  Offers a worker's tools. The calling process then receives:

    * `{Wardrik.Workers, :call, call, name, arguments, meta}` for each call to a tool.
    * `{Wardrik.Workers, :cancel, call}` when a call is cancelled.

  A server that serves tool workers defines `offer/1`. The callback is optional only while the
  deprecated `offer/2` remains.
  """
  @callback offer(Wardrik.Server.Offer.t()) :: :ok | {:error, term()}

  @doc """
  Offers a worker's `tools` in `scope`. Define `offer/1` instead.

  If a module defines only `offer/2`, the HTTP endpoint calls `offer/2` through an adapter and
  logs a warning when the endpoint starts. The adapter drops `since`, the time the worker
  connected. A later 0.x release removes the adapter and this callback.
  """
  @doc deprecated: "Define offer/1, which takes a Wardrik.Server.Offer."
  @callback offer(scope :: Wardrik.Scope.t(), tools :: [map()]) :: :ok | {:error, term()}

  @optional_callbacks offer: 1, offer: 2

  @doc "Answers the worker's `call` with the JSON-RPC `message`."
  @callback answer(call :: term(), message :: map()) :: :ok
end
