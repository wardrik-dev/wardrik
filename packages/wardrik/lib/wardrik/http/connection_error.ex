if Code.ensure_loaded?(DBConnection.ConnectionError) do
  defimpl Plug.Exception, for: DBConnection.ConnectionError do
    @moduledoc """
    Answers `503` for a store connection that failed or that the pool dropped from its queue.
    The store recovers once its load falls, so the client can send the request again.

    `Wardrik.HTTP` answers requests, and `Wardrik.Store.Ecto` is the store that uses these
    connections. See [Storage](storage.md).
    """

    @impl Plug.Exception
    def status(_error), do: 503

    @impl Plug.Exception
    def actions(_error), do: []
  end
end
