defmodule WardrikWeb.Timeline.Surfaces do
  @moduledoc """
  Gathers the A2UI surfaces that an agent shows with the tool `show`, across the steps of a
  conversation, so that each surface is drawn once and changes in place.

  A surface's home is the step whose call created it. The home draws the surface with every
  message about it so far, in the order of the conversation. A later step that changes the surface
  draws nothing, and says that it changed the surface above. A `createSurface` with an ID that
  exists already starts a new surface at its own step.

  The timeline's items are a stream, so the page doesn't keep them. This keeps only the messages of
  each `show` call, by item, and how many messages each home was last given. When a step changes a
  surface whose home is in an item the page doesn't send again, `put_items/3` returns the home's
  ID and messages, so the page can update that one component without drawing its item again.
  """

  @enforce_keys [:shown, :given]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{
          shown: %{String.t() => [{non_neg_integer(), [map()]}]},
          given: %{String.t() => non_neg_integer()}
        }

  @doc "Returns a record with no surfaces."
  @spec new() :: t()
  def new, do: %__MODULE__{shown: %{}, given: %{}}

  @doc """
  Records the `show` calls of `items`, and marks their steps for drawing.

  The option `:order` lists the IDs of every item the page shows, oldest first. Each step of a `show` call gets
  `"drawn"`, a list of `%{"id" => element_id, "messages" => messages}` for the surfaces it is the
  home of, and `"changed"`, the IDs of the surfaces it changes that are drawn above. Returns the
  record, the marked items, and `{element_id, messages}` for each home outside `items` with new
  messages.
  """
  @spec put_items(t(), [map()], order: [String.t()]) :: {t(), [map()], [{String.t(), [map()]}]}
  def put_items(%__MODULE__{} = surfaces, items, opts) do
    order = Keyword.fetch!(opts, :order)
    shown = Enum.reduce(items, surfaces.shown, &record_item/2)
    {homes, changes} = gather(shown, order)
    sent = MapSet.new(items, & &1["id"])

    updates =
      homes
      |> Enum.reject(fn {_id, home} -> MapSet.member?(sent, home.item) end)
      |> Enum.filter(fn {id, home} -> length(home.messages) > Map.get(surfaces.given, id, 0) end)
      |> Enum.map(fn {id, home} -> {id, home.messages} end)

    given = Map.new(homes, fn {id, home} -> {id, length(home.messages)} end)
    marked = Enum.map(items, &mark_item(&1, homes, changes))

    {%__MODULE__{shown: shown, given: given}, marked, updates}
  end

  defp record_item(%{"id" => id} = item, shown) do
    case list_calls(item) do
      [] -> Map.delete(shown, id)
      calls -> Map.put(shown, id, calls)
    end
  end

  defp list_calls(item) do
    item
    |> Map.get("steps", [])
    |> Enum.with_index()
    |> Enum.flat_map(&read_call/1)
  end

  defp read_call(
         {%{
            "type" => "tool",
            "status" => "ok",
            "arguments" => %{"messages" => messages},
            "result" => %{"surfaces" => surfaces}
          }, index}
       )
       when is_list(messages) and is_list(surfaces),
       do: [{index, messages}]

  defp read_call(_step), do: []

  defp gather(shown, order) do
    order
    |> Enum.flat_map(fn item -> list_messages(shown, item) end)
    |> Enum.reduce({%{}, %{}, %{}}, &place_message/2)
    |> finish()
  end

  defp list_messages(shown, item) do
    for {index, messages} <- Map.get(shown, item, []),
        message <- messages,
        id = name_surface(message),
        is_binary(id),
        do: {item, index, id, message}
  end

  defp name_surface(message) when is_map(message) do
    Enum.find_value(message, fn
      {_kind, %{"surfaceId" => id}} -> id
      _field -> nil
    end)
  end

  defp name_surface(_message), do: nil

  defp place_message(
         {item, index, surface, %{"createSurface" => _body} = message},
         {open, homes, changes}
       ) do
    home = name_home(item, index, surface)
    entry = %{item: item, index: index, messages: [message]}
    {Map.put(open, surface, home), Map.put(homes, home, entry), changes}
  end

  defp place_message({item, index, surface, message}, {open, homes, changes}) do
    case Map.fetch(open, surface) do
      {:ok, home} ->
        homes = Map.update!(homes, home, &%{&1 | messages: [message | &1.messages]})
        {open, homes, note_change(changes, homes[home], item, index, surface)}

      :error ->
        {open, homes, add_change(changes, item, index, surface)}
    end
  end

  defp note_change(changes, %{item: item, index: index}, item, index, _surface), do: changes

  defp note_change(changes, _home, item, index, surface),
    do: add_change(changes, item, index, surface)

  defp add_change(changes, item, index, surface),
    do: Map.update(changes, {item, index}, [surface], &Enum.uniq(&1 ++ [surface]))

  defp finish({_open, homes, changes}) do
    ordered =
      Map.new(homes, fn {id, home} -> {id, %{home | messages: Enum.reverse(home.messages)}} end)

    {ordered, changes}
  end

  defp name_home(item, index, surface), do: "item-#{item}-step-#{index}-#{surface}"

  defp mark_item(%{"id" => item, "steps" => [_ | _] = steps} = record, homes, changes) do
    marked =
      steps
      |> Enum.with_index()
      |> Enum.map(fn {step, index} -> mark_step(step, item, index, homes, changes) end)

    %{record | "steps" => marked}
  end

  defp mark_item(record, _homes, _changes), do: record

  defp mark_step(step, item, index, homes, changes) do
    drawn =
      for {id, %{item: ^item, index: ^index, messages: messages}} <- Enum.sort(homes),
          do: %{"id" => id, "messages" => messages}

    case {drawn, Map.get(changes, {item, index}, [])} do
      {[], []} -> step
      {drawn, changed} -> Map.merge(step, %{"drawn" => drawn, "changed" => changed})
    end
  end
end
