defmodule WardrikDaemon.SearchService do
  @moduledoc """
  Answers `web_search` with the HTTP service that `services.search` in `config.yaml` names. Use it to
  search with any provider, or to keep the provider's key out of the deployment.

  An agent whose own keys hold `BRAVE_API_KEY` searches with that key and not with the service.

  Each search is a `POST` to the service's `url`, with its token in the `authorization` header in the
  form `Bearer TOKEN`. The body has the arguments that the agent gave:

      {"query": "elixir release", "count": 10, "freshness": "pw", "max_tokens": 4096}

  Only `query` is always there. `published_between`, such as `"2025-01-01to2025-06-30"`, can take the
  place of `freshness`. The service answers `200` with the pages that it found:

      {"results": [{"url": "https://...", "title": "...", "snippets": ["..."], "age": "October 1, 2026"}]}

  To refuse a search, the service answers another status. If that answer has an `error` text, the agent
  reads it. The agent's search is tried again after a `429` or a `5xx`.

  ## Options

    * `:wardrik` - required. The Wardrik whose vault holds the token.
    * `:service` - required. The `WardrikDaemon.Config.Services` to search with.
    * `:brave` - required. The name that `WardrikBrave` runs under.
    * `:req_options` - merged into every request. `[]` unless set.
  """

  @behaviour Wardrik.Capability

  alias Wardrik.Owned
  alias Wardrik.Principal
  alias WardrikBrave.Unavailable
  alias WardrikBrave.WebSearch

  @receive_timeout :timer.seconds(30)

  @impl Wardrik.Capability
  def tools(context, opts) do
    case Wardrik.Keys.fetch(context, "BRAVE_API_KEY") do
      {:ok, _key} ->
        [WebSearch.tool(opts[:brave], context)]

      {:error, _none} ->
        [WebSearch.build(fn args, _context -> search(args, opts) end)]
    end
  end

  defp search(args, opts) do
    service = Keyword.fetch!(opts, :service)

    with {:ok, token} <- fetch_token(opts[:wardrik], service.key) do
      options = Keyword.get(opts, :req_options, [])

      [
        url: service.url,
        json: args,
        auth: {:bearer, token},
        receive_timeout: @receive_timeout,
        retry: false
      ]
      |> Keyword.merge(options)
      |> Req.post()
      |> read_answer()
    end
  end

  defp fetch_token(wardrik, name) do
    vault =
      wardrik
      |> Wardrik.Instance.fetch!()
      |> Wardrik.vault()

    with {:error, _none} <-
           Wardrik.Vault.fetch(vault, %Principal{id: Owned.deployment()}, name, kind: :api_key),
         do: {:error, "Web search has no key yet. A person seals #{name} for the deployment."}
  end

  defp read_answer({:ok, %Req.Response{status: 200, body: %{"results" => results}}})
       when is_list(results),
       do: {:ok, %{"results" => results, "count" => length(results)}}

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
