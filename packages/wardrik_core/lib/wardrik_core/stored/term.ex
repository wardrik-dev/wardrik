defmodule WardrikCore.Stored.Term do
  @moduledoc false

  # Keeps data whose shape another library or your app decides, such as a provider's metadata on
  # a message, as JSON that reads back the same. JSON's own values are kept as they are. Others
  # are tagged: `{"$atom": "anthropic"}`, `{"$bytes": base64}`, `{"$tuple": [...]}`,
  # `{"$datetime": iso8601}`, a map with atom keys as `{"$atom_keys": {...}}`, and any other map
  # as `{"$map": [[key, value], ...]}`.

  @spec dump(term()) :: Wardrik.Format.json()
  def dump(value) when is_nil(value) or is_boolean(value) or is_number(value), do: value
  def dump(value) when is_atom(value), do: %{"$atom" => Atom.to_string(value)}

  def dump(value) when is_binary(value) do
    if String.valid?(value), do: value, else: %{"$bytes" => Base.encode64(value)}
  end

  def dump(value) when is_list(value), do: Enum.map(value, &dump/1)
  def dump(value) when is_tuple(value), do: %{"$tuple" => dump(Tuple.to_list(value))}
  def dump(%DateTime{} = value), do: %{"$datetime" => DateTime.to_iso8601(value)}

  def dump(%_{} = value),
    do: raise(ArgumentError, "#{inspect(value)} can't be kept: give its kind a format")

  def dump(value) when is_map(value), do: map(value)

  defp map(value) do
    cond do
      Enum.all?(value, fn {key, _value} -> plain?(key) end) ->
        Map.new(value, fn {key, value} -> {key, dump(value)} end)

      Enum.all?(value, fn {key, _value} -> is_atom(key) end) ->
        %{
          "$atom_keys" =>
            Map.new(value, fn {key, value} -> {Atom.to_string(key), dump(value)} end)
        }

      true ->
        %{"$map" => Enum.map(value, fn {key, value} -> [dump(key), dump(value)] end)}
    end
  end

  defp plain?(key), do: is_binary(key) and not String.starts_with?(key, "$")

  @spec load(Wardrik.Format.json()) :: {:ok, term()} | {:error, String.t()}
  def load(json) do
    {:ok, load_or_throw(json)}
  catch
    {:unreadable, reason} -> {:error, reason}
  end

  @doc "As `load/1`, but throws `{:unreadable, reason}`, for codecs that read many values."
  @spec load_or_throw(Wardrik.Format.json()) :: term()
  def load_or_throw(json), do: load_with(json, &atom!/1)

  @doc """
  As `load_or_throw/1`, but reads each atom back as its name, a string, so it never needs an atom
  this release doesn't have. For values that are JSON to whoever reads them.
  """
  @spec load_atoms_as_strings(Wardrik.Format.json()) :: term()
  def load_atoms_as_strings(json), do: load_with(json, & &1)

  defp load_with(%{"$atom" => name}, read_atom), do: read_atom.(name)
  defp load_with(%{"$bytes" => bytes}, _read_atom), do: Base.decode64!(bytes)

  defp load_with(%{"$tuple" => items}, read_atom) do
    items
    |> Enum.map(&load_with(&1, read_atom))
    |> List.to_tuple()
  end

  defp load_with(%{"$datetime" => iso}, _read_atom) do
    {:ok, value, _offset} = DateTime.from_iso8601(iso)
    value
  end

  defp load_with(%{"$atom_keys" => map}, read_atom),
    do: Map.new(map, fn {key, value} -> {read_atom.(key), load_with(value, read_atom)} end)

  defp load_with(%{"$map" => pairs}, read_atom) do
    Map.new(pairs, fn [key, value] -> {load_with(key, read_atom), load_with(value, read_atom)} end)
  end

  defp load_with(map, read_atom) when is_map(map),
    do: Map.new(map, fn {key, value} -> {key, load_with(value, read_atom)} end)

  defp load_with(list, read_atom) when is_list(list),
    do: Enum.map(list, &load_with(&1, read_atom))

  defp load_with(value, _read_atom), do: value

  @doc """
  Returns `value` as encoding it to JSON and decoding it again gives it: atoms become strings
  and every map key a string. Use it for values whose readers only see their JSON, such as what a
  tool answers, so nothing kept names an atom a later release may not have. A value JSON can't
  encode is kept as its `inspect/1` text.
  """
  @spec json_round_trip(term()) :: Wardrik.Format.json()
  def json_round_trip(value) do
    value
    |> JSON.encode!()
    |> JSON.decode!()
  rescue
    _not_json in [Protocol.UndefinedError, ArgumentError] -> inspect(value)
  end

  @doc "Returns the atom `name`, which this release must already have, or throws."
  @spec atom!(String.t()) :: atom()
  def atom!(name) do
    String.to_existing_atom(name)
  rescue
    ArgumentError -> throw({:unreadable, "it names #{name}, which this release doesn't have"})
  end
end
