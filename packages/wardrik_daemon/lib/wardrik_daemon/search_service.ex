defmodule WardrikDaemon.SearchService do
  @moduledoc """
  A `Wardrik.Search` backend that asks an HTTP service. A search tool uses it when `services` in
  `config.yaml` has an entry with the tool's name. See `WardrikDaemon.Config.Services`.

  Each search is a `POST` to the service's `url`, with its token in the `authorization` header in the
  form `Bearer TOKEN`:

      {"query": "elixir release", "count": 10, "max_tokens": 4096}

  When the agent asks for pages from a period, the body also has `published_from` and `published_to`, the
  first and last dates, such as `"2025-01-01"`. The service answers `200` with what it found:

      {"results": [{"url": "https://...", "title": "...", "snippets": ["..."], "age": "October 1, 2026"}]}

  To refuse a search, the service answers another status. If that answer has an `error` text, the agent
  reads it. The agent's search is tried again after a `429` or a `5xx`.

  ## Options

    * `:wardrik` - required. The Wardrik whose vault holds the token.
    * `:service` - required. The `WardrikDaemon.Config.Services` to search with.
  """

  @behaviour Wardrik.Search

  alias Wardrik.Owned
  alias Wardrik.Principal
  alias WardrikDaemon.SearchService.Unavailable

  @receive_timeout :timer.seconds(30)

  @impl Wardrik.Search
  def search(request, opts) do
    service = Keyword.fetch!(opts, :service)

    with {:ok, token} <- fetch_token(opts[:wardrik], service.bearer_token) do
      [
        url: service.url,
        json: build_body(request),
        auth: {:bearer, token},
        receive_timeout: @receive_timeout,
        retry: false
      ]
      |> Req.post()
      |> read_answer()
    end
  end

  @doc "Returns `:ok`. A search says when the vault doesn't hold the token."
  @impl Wardrik.Search
  def check(_context, _opts), do: :ok

  defp build_body(request) do
    request
    |> Map.take([:query, :count, :max_tokens])
    |> put_published(request.published)
  end

  defp put_published(body, nil), do: body

  defp put_published(body, %Date.Range{first: first, last: last}),
    do: Map.merge(body, %{published_from: first, published_to: last})

  defp fetch_token(wardrik, name) do
    vault =
      wardrik
      |> Wardrik.Instance.fetch!()
      |> Wardrik.vault()

    with {:error, _none} <-
           Wardrik.Vault.fetch(vault, %Principal{id: Owned.deployment()}, name, kind: :api_key),
         do: {:error, "This search has no token yet. A person seals #{name} for the deployment."}
  end

  defp read_answer({:ok, %Req.Response{status: 200, body: %{"results" => results}}})
       when is_list(results),
       do: {:ok, results}

  defp read_answer({:ok, %Req.Response{status: 429}}),
    do: raise(Unavailable, "The search service is limiting searches just now.")

  defp read_answer({:ok, %Req.Response{status: status}}) when status >= 500,
    do: raise(Unavailable, "The search service answered #{status}.")

  defp read_answer({:ok, %Req.Response{body: %{"error" => why}}}) when is_binary(why),
    do: {:error, why}

  defp read_answer({:ok, %Req.Response{status: status}}),
    do: {:error, "The search service answered #{status} without results."}

  defp read_answer({:error, reason}),
    do: raise(Unavailable, "The search service didn't answer: #{Exception.message(reason)}")
end

defmodule WardrikDaemon.SearchService.Unavailable do
  @moduledoc "Raised when a search service fails in a way that a retry may fix."
  defexception [:message]
end
