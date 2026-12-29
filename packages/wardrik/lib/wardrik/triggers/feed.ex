defmodule Wardrik.Triggers.Feed do
  @moduledoc """
  The source behind a trigger's `feed` key. The key holds one RSS or Atom feed URL, or a list of
  them. See `Wardrik.Triggers.Source`.

  [Triggers](triggers.md) introduces triggers.

    * The first poll of a feed only notes what it holds. Later polls ask about entries not seen
      before, oldest first.
    * A feed that answers with an error is logged and polled again next run. A run fails only
      when no feed reads.
    * Requests send the feed's `ETag` and `Last-Modified` back, so an unchanged feed answers 304.

  `Wardrik.Triggers` always includes this source. Its options are the `Req` options for its
  requests.
  """

  @behaviour Saxy.Handler
  @behaviour Wardrik.Triggers.Source

  alias Wardrik.Triggers.Source.Poll

  require Logger

  @shown 20
  @remembered 500
  @summary 500

  @type entry() :: %{
          id: String.t(),
          title: String.t() | nil,
          link: String.t() | nil,
          date: String.t() | nil,
          summary: String.t() | nil
        }

  @entries ~w(item entry)
  @fields %{
    "title" => :title,
    "link" => :link,
    "guid" => :id,
    "id" => :id,
    "pubDate" => :date,
    "published" => :date,
    "updated" => :date,
    "description" => :summary,
    "summary" => :summary,
    "content" => :summary
  }

  @impl Wardrik.Triggers.Source
  def key(_opts), do: "feed"

  @impl Wardrik.Triggers.Source
  def decode(url, _opts) when is_binary(url), do: {:ok, [url]}

  def decode(urls, _opts) when is_list(urls) and urls != [] do
    if Enum.all?(urls, &is_binary/1),
      do: {:ok, urls},
      else: {:error, "a feed is a URL, or a list of them"}
  end

  def decode(_urls, _opts), do: {:error, "a feed is a URL, or a list of them"}

  @impl Wardrik.Triggers.Source
  def encode(urls, _opts), do: urls

  @doc """
  Reads each feed URL in the poll's settings and returns the entries it hasn't seen before. The
  poll's `kept` is what the previous poll returned, keyed by URL. `req_options` are passed to
  `Req`.
  """
  @impl Wardrik.Triggers.Source
  def poll(%Poll{settings: urls, kept: kept}, req_options) do
    kept = kept || %{}
    read = Map.new(urls, fn url -> {url, fetch(req_options, url, kept[url])} end)
    new = for {_url, {:ok, entries, _state}} <- read, entry <- entries, do: entry
    kept = merge_states(kept, read)

    cond do
      Enum.all?(read, &match?({_url, {:error, _why}}, &1)) -> {:error, "no feed could be read"}
      new == [] -> {:nothing_new, kept}
      true -> {:new, outside(new), kept}
    end
  end

  defp fetch(req_options, url, kept) do
    options = [headers: conditional(kept), retry: :transient, max_retries: 3]

    case Req.get(url, options ++ req_options) do
      {:ok, %{status: 304}} ->
        {:ok, [], kept}

      {:ok, %{status: 200, body: body} = response} ->
        fresh(url, body, response, kept)

      {:ok, %{status: status}} ->
        unread(url, "it answered #{status}")

      {:error, error} ->
        why = Exception.message(error)
        unread(url, why)
    end
  end

  defp fresh(url, body, response, kept) do
    case parse(body) do
      {:ok, entries} -> note(entries, response, kept)
      {:error, why} -> unread(url, why)
    end
  end

  # The first read of a feed only remembers what it holds, so the agent isn't asked about a
  # feed's whole history.
  defp note(entries, response, nil) do
    seen =
      entries
      |> Enum.map(& &1.id)
      |> Enum.take(@remembered)

    {:ok, [], state(response, seen)}
  end

  defp note(entries, response, kept) do
    {new, seen} = filter_unseen(entries, kept["seen"])
    {:ok, new, state(response, seen)}
  end

  defp unread(url, why) do
    Logger.warning("The feed #{url} wasn't read: #{why}")
    {:error, why}
  end

  defp state(response, seen) do
    etag = Req.Response.get_header(response, "etag")
    modified = Req.Response.get_header(response, "last-modified")
    %{"seen" => seen, "etag" => List.first(etag), "modified" => List.first(modified)}
  end

  defp conditional(nil), do: []

  defp conditional(kept) do
    headers = [{"if-none-match", kept["etag"]}, {"if-modified-since", kept["modified"]}]
    Enum.reject(headers, fn {_name, value} -> is_nil(value) end)
  end

  defp merge_states(kept, read) do
    states =
      Map.new(read, fn
        {url, {:ok, _entries, state}} -> {url, state}
        {url, {:error, _why}} -> {url, Map.get(kept, url)}
      end)

    Map.reject(states, fn {_url, state} -> is_nil(state) end)
  end

  @doc "Parses the entries of an RSS or Atom feed, in feed order."
  @spec parse(String.t()) :: {:ok, [entry()]} | {:error, String.t()}
  def parse(xml) do
    case Saxy.parse_string(xml, __MODULE__, %{entries: [], entry: nil, field: nil}) do
      {:ok, entries} -> {:ok, entries}
      {:error, error} -> {:error, "the feed doesn't read: #{Exception.message(error)}"}
    end
  end

  @doc """
  Returns the entries not in `seen`, oldest first, and the updated `seen`.

  The updated `seen` keeps the newest #{@remembered} ids.
  """
  @spec filter_unseen([entry()], [String.t()]) :: {[entry()], [String.t()]}
  def filter_unseen(entries, seen) do
    known = MapSet.new(seen)

    new =
      entries
      |> Enum.reject(&MapSet.member?(known, &1.id))
      |> Enum.reverse()

    {new, Enum.take(Enum.map(Enum.reverse(new), & &1.id) ++ seen, @remembered)}
  end

  @doc "Appends up to #{@shown} entries to `prompt`, and a count of the rest."
  @spec prompt(String.t(), [entry()]) :: String.t()
  def prompt(prompt, entries), do: prompt <> "\n\n" <> outside(entries)

  @doc "Up to #{@shown} of `entries` in the form a prompt shows, and a count of the rest."
  @spec outside([entry()]) :: String.t()
  def outside(entries) do
    {shown, rest} = Enum.split(entries, @shown)
    more = if rest == [], do: [], else: ["And #{length(rest)} more."]
    Enum.join(Enum.map(shown, &describe/1) ++ more, "\n\n")
  end

  @impl Saxy.Handler
  def handle_event(:start_element, {name, _attributes}, state) when name in @entries,
    do: {:ok, %{state | entry: %{id: nil, title: nil, link: nil, date: nil, summary: nil}}}

  def handle_event(:start_element, {"link", attributes}, %{entry: %{} = entry} = state) do
    case List.keyfind(attributes, "href", 0) do
      {"href", href} -> {:ok, %{state | entry: %{entry | link: entry.link || href}}}
      nil -> {:ok, %{state | field: :link}}
    end
  end

  def handle_event(:start_element, {name, _attributes}, %{entry: %{}} = state),
    do: {:ok, %{state | field: Map.get(@fields, name)}}

  def handle_event(:characters, text, %{entry: %{} = entry, field: field} = state)
      when not is_nil(field),
      do: {:ok, %{state | entry: Map.update!(entry, field, &((&1 || "") <> text))}}

  def handle_event(:cdata, text, state), do: handle_event(:characters, text, state)

  def handle_event(:end_element, name, %{entry: %{} = entry} = state) when name in @entries,
    do: {:ok, %{state | entries: [identify(entry) | state.entries], entry: nil, field: nil}}

  def handle_event(:end_element, _name, state), do: {:ok, %{state | field: nil}}
  def handle_event(:end_document, _data, state), do: {:ok, Enum.reverse(state.entries)}
  def handle_event(_event, _data, state), do: {:ok, state}

  defp identify(entry) do
    entry = Map.new(entry, fn {key, value} -> {key, trim(value)} end)
    %{entry | id: entry.id || entry.link || entry.title}
  end

  defp trim(nil), do: nil
  defp trim(text), do: String.trim(text)

  defp describe(entry) do
    [
      entry.title,
      entry.link,
      entry.date,
      entry.summary && String.slice(entry.summary, 0, @summary)
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join("\n")
  end
end
