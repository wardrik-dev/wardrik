defmodule WardrikBrave.Client do
  @moduledoc """
  Calls Brave's LLM Context API, keeping each result's URL, title, passages and date.

  Raises `WardrikBrave.Unavailable` on a rate limit, a 5xx or a dropped connection, so the tool
  runner retries.
  """

  alias Wardrik.Search.Request

  @path "/res/v1/llm/context"
  @receive_timeout 30_000

  @doc """
  Runs one search. Returns `{:error, message}` if `settings` has no `:api_key`, or if Brave answers with
  a 4xx other than 429.
  """
  @spec search(map(), Request.t()) :: {:ok, [Wardrik.Search.result()]} | {:error, String.t()}
  def search(settings, request) do
    with :ok <- check(settings), do: post(settings, build_params(request))
  end

  @doc "Says whether `settings` has a key, and if it doesn't, how to give it one."
  @spec check(map()) :: :ok | {:error, String.t()}
  def check(%{api_key: key} = settings) when key in [nil, ""], do: {:error, no_key(settings)}
  def check(_settings), do: :ok

  defp build_params(request) do
    put_published(
      %{
        "q" => request.query,
        "count" => request.count,
        "maximum_number_of_tokens" => request.max_tokens
      },
      request.published
    )
  end

  defp put_published(params, nil), do: params

  defp put_published(params, %Date.Range{first: first, last: last}),
    do: Map.put(params, "freshness", "#{first}to#{last}")

  defp post(settings, params) do
    options =
      [
        json: params,
        headers: %{"x-subscription-token" => settings.api_key, "accept" => "application/json"},
        receive_timeout: @receive_timeout,
        retry: false
      ] ++
        settings.req_options

    case Req.post(settings.base_url <> @path, options) do
      {:ok, %Req.Response{status: 200, body: body}} ->
        {:ok, summarize(body)}

      {:ok, %Req.Response{status: 429}} ->
        raise WardrikBrave.Unavailable, "Brave is limiting searches just now."

      {:ok, %Req.Response{status: status}} when status >= 500 ->
        raise WardrikBrave.Unavailable, "Brave's search answered #{status}."

      {:ok, %Req.Response{status: status}} ->
        {:error, "Brave's search answered #{status}."}

      {:error, reason} ->
        raise WardrikBrave.Unavailable,
              "Brave's search didn't answer: #{Exception.message(reason)}"
    end
  end

  @doc """
  Returns the results in Brave's answer. Each has `"url"`, `"title"`, `"snippets"` and, where known,
  `"age"`.
  """
  @spec summarize(term()) :: [Wardrik.Search.result()]
  def summarize(%{} = body) do
    sources = Map.get(body, "sources", %{})
    for %{} = entry <- generic(body["grounding"]), do: result(entry, sources)
  end

  def summarize(_body), do: []

  defp generic(%{"generic" => generic}) when is_list(generic), do: generic
  defp generic(_grounding), do: []

  defp result(entry, sources) do
    result = %{
      "url" => entry["url"],
      "title" => entry["title"],
      "snippets" => Map.get(entry, "snippets", []),
      "age" => age(sources, entry["url"])
    }

    Map.reject(result, fn {_key, value} -> is_nil(value) end)
  end

  defp age(sources, url) do
    case sources do
      %{^url => %{"age" => [readable | _rest]}} -> readable
      _unknown -> nil
    end
  end

  @doc "Says there's no key, and how to give one: the settings' `:key_help`, or a general line."
  @spec no_key(map()) :: String.t()
  def no_key(%{key_help: help}) when is_binary(help), do: "Web search has no key yet. " <> help

  def no_key(_settings),
    do: "Web search has no key yet. Whoever runs the deployment gives it one in brave.api_key."
end

defmodule WardrikBrave.Unavailable do
  @moduledoc "Raised when a search fails in a way that a retry may fix."
  defexception [:message]
end
