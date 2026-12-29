defmodule Wardrik.HTTP.OfferAdapter do
  @moduledoc """
  Sends a worker's offer to a `Wardrik.Server` module that defines only the deprecated `offer/2`.

  `Wardrik.Workers` introduces workers and offers, and [HTTP](http.md) introduces the endpoint.

  `Wardrik.HTTP.Endpoint` checks its `:server` module once, when the endpoint starts:

    1. If the module defines `offer/1`, a worker calls `offer/1` with a `Wardrik.Server.Offer`.
    2. If the module defines only `offer/2`, a worker calls `offer/2` through this adapter with
       the offer's scope and tools. The adapter drops `since`, the time the worker connected. The
       endpoint logs one warning that names the module.

  A later 0.x release removes this adapter and `offer/2`. Define `offer/1` before then.
  """

  alias Wardrik.Server.Offer

  require Logger

  @doc """
  Returns the `{module, function, args}` that a worker applies with its `Wardrik.Server.Offer`
  first. If `server` defines only `offer/2`, the function logs a deprecation warning.
  """
  @spec wrap(module()) :: {module(), atom(), [module()]}
  def wrap(server) do
    if define_only_old?(server) do
      warn(server)
      {__MODULE__, :offer, [server]}
    else
      {server, :offer, []}
    end
  end

  @doc "Calls `server`'s deprecated `offer/2` with the scope and tools of `offer`."
  @spec offer(Offer.t(), module()) :: :ok | {:error, term()}
  def offer(%Offer{scope: scope, tools: tools}, server), do: server.offer(scope, tools)

  defp define_only_old?(server) do
    Code.ensure_compiled(server)
    function_exported?(server, :offer, 2) and not function_exported?(server, :offer, 1)
  end

  defp warn(server) do
    Logger.warning(
      "#{inspect(server)} defines offer/2, which is deprecated. Define offer/1, which takes a " <>
        "%Wardrik.Server.Offer{} with the worker's scope, tools and since. A later 0.x release " <>
        "removes offer/2."
    )
  end
end
