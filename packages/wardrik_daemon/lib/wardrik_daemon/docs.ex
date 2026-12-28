defmodule WardrikDaemon.Docs do
  @moduledoc """
  Searches and reads Wardrik's documentation. The `docs.search` and `docs.read` operations and
  the `help` tools use it.

      docs = %WardrikDaemon.Docs{}
      {:ok, %{"pages" => pages}} = WardrikDaemon.Docs.search(docs, "edit an agent file")
      {:ok, %{"markdown" => markdown}} = WardrikDaemon.Docs.read(docs, hd(pages)["url"])

    * The documentation comes from `:url`, every page in one JSON document. The docs site
      publishes it at `https://docs.wardrik.tech/pages.json`.
    * It's fetched on first use and kept in `:persistent_term` for an hour, since it changes
      rarely and every search reads it. If a later fetch fails, the copy it has is used.
    * The docs site describes the latest release, so a page can describe what an older daemon
      doesn't have yet.

  ## Fields

    * `:url` - where the pages are. `https://docs.wardrik.tech/pages.json` unless set.
    * `:req_options` - more options for `Req`, such as a test's `:plug`.
  """

  alias Wardrik.Error

  @kept :timer.hours(1)
  @found 5

  defstruct url: "https://docs.wardrik.tech/pages.json", req_options: []

  @type t() :: %__MODULE__{url: String.t(), req_options: keyword()}

  @doc """
  Returns the pages that best match `query`, best first, at most five. Each has its title, URL
  and description.
  """
  @spec search(t(), String.t()) :: {:ok, %{String.t() => [map()]}} | {:error, Error.t()}
  def search(%__MODULE__{} = docs, query) do
    with {:ok, pages} <- load_pages(docs) do
      found = find_pages(pages, query)
      {:ok, %{"pages" => found}}
    end
  end

  @doc "Returns the page at `url`, in the shape that `search/2` gave it, with its Markdown."
  @spec read(t(), String.t()) :: {:ok, %{String.t() => String.t()}} | {:error, Error.t()}
  def read(%__MODULE__{} = docs, url) do
    with {:ok, pages} <- load_pages(docs), do: find_page(pages, url)
  end

  defp find_pages(pages, query) do
    words =
      query
      |> String.downcase()
      |> String.split(~r/\W+/u, trim: true)

    pages
    |> Enum.map(&{score_page(&1, words), &1})
    |> Enum.filter(fn {score, _page} -> score > 0 end)
    |> Enum.sort_by(fn {score, _page} -> score end, :desc)
    |> Enum.take(@found)
    |> Enum.map(fn {_score, page} -> Map.take(page, ["title", "url", "description"]) end)
  end

  defp score_page(page, words) do
    title = String.downcase(page["title"])
    description = String.downcase(page["description"] || "")
    body = String.downcase(page["markdown"])

    Enum.sum_by(words, fn word ->
      count_word(title, word) * 10 + count_word(description, word) * 4 +
        min(count_word(body, word), 10)
    end)
  end

  defp count_word(text, word), do: length(String.split(text, word)) - 1

  defp find_page(pages, url) do
    case Enum.find(pages, &(&1["url"] == url or String.trim_trailing(&1["url"], "/") == url)) do
      nil ->
        {:error, Error.new(:not_found, "There's no page #{url}. Use a URL that a search gave.")}

      page ->
        {:ok, Map.take(page, ["title", "url", "markdown"])}
    end
  end

  defp load_pages(%__MODULE__{url: url} = docs) do
    now = System.monotonic_time(:millisecond)

    case :persistent_term.get({__MODULE__, url}, nil) do
      {at, pages} when now - at < @kept -> {:ok, pages}
      kept -> fetch_pages(docs, now, kept)
    end
  end

  defp fetch_pages(%__MODULE__{url: url, req_options: req_options}, now, kept) do
    case Req.get(url, [retry: false] ++ req_options) do
      {:ok, %Req.Response{status: 200, body: %{"pages" => pages}}} ->
        :persistent_term.put({__MODULE__, url}, {now, pages})
        {:ok, pages}

      _failed ->
        use_kept(kept, url)
    end
  end

  defp use_kept({_at, pages}, _url), do: {:ok, pages}

  defp use_kept(nil, url),
    do:
      {:error,
       Error.new(
         :unavailable,
         "The documentation at #{url} didn't load. It's also at https://docs.wardrik.tech."
       )}
end
