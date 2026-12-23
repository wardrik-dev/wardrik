defmodule WardrikBrave.Client do
  @moduledoc """
  Calls Brave's LLM Context API, keeping each result's URL, title, passages and date.

  Raises `WardrikBrave.Unavailable` on a rate limit, a 5xx or a dropped connection, so the tool
  runner retries.
  """

  @path "/res/v1/llm/context"
  @receive_timeout 30_000

  @doc """
  Runs one search.

  `params` are the API's own, such as `"q"`. Returns `{:error, message}` if `settings` has no
  `:api_key`, or if Brave answers with a 4xx other than 429.
  """
  @spec search(map(), map()) :: {:ok, map()} | {:error, String.t()} | no_return()
  def search(%{api_key: key} = settings, _params) when key in [nil, ""],
    do: {:error, no_key(settings)}

  def search(settings, params) do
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
  Returns `%{"results" => [...], "count" => n}`. Each result has `"url"`, `"title"`, `"snippets"`
  and, where known, `"age"`.
  """
  @spec summarize(term()) :: map()
  def summarize(%{} = body) do
    sources = Map.get(body, "sources", %{})
    results = for %{} = entry <- generic(body["grounding"]), do: result(entry, sources)
    %{"results" => results, "count" => length(results)}
  end

  def summarize(_body), do: %{"results" => [], "count" => 0}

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
    do: "Web search has no key yet. Whoever runs the deployment gives it one, as brave.api_key."
end

defmodule WardrikBrave.Unavailable do
  @moduledoc "Raised when a search fails in a way that a retry may fix."
  defexception [:message]
end
