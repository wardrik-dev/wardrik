defmodule Wardrik.EventLog.Encoder.Value do
  @moduledoc false

  alias ReqLLM.Message.ContentPart
  alias Wardrik.Principal
  alias Wardrik.Reason

  @limit 64 * 1024
  @string_limits [60 * 1024, 32 * 1024, 8 * 1024, 2 * 1024, 512]

  @doc "Encodes a message. Uses `id`, or the id in its metadata."
  @spec message(ReqLLM.Message.t(), String.t() | nil) :: map()
  def message(%ReqLLM.Message{} = message, id \\ nil) do
    %{"role" => Atom.to_string(message.role), "parts" => parts(message)}
    |> put("id", id || message.metadata[:id])
    |> put("name", message.name)
  end

  @doc "Encodes why something failed in OpenTelemetry's `error.type` and a message."
  @spec error(term()) :: map()
  def error(%{__exception__: true} = exception),
    do: %{"type" => short_name(exception.__struct__), "message" => Reason.message(exception)}

  def error(reason) when is_binary(reason), do: %{"type" => "error", "message" => reason}

  def error(reason) when is_atom(reason),
    do: %{"type" => Atom.to_string(reason), "message" => Reason.message(reason)}

  def error(reason) when is_tuple(reason) and tuple_size(reason) > 0,
    do: encode_tagged(elem(reason, 0), reason)

  def error(reason), do: encode_tagged(nil, reason)

  @doc "Encodes the tokens a model call read and wrote. Returns `nil` if there are none."
  @spec usage(map()) :: map() | nil
  def usage(%{input_tokens: input, output_tokens: output} = measurements) do
    cache_read = cache_read(measurements)
    put(%{"input_tokens" => input, "output_tokens" => output}, "cache_read", cache_read)
  end

  def usage(_measurements), do: nil

  defp cache_read(%{cache_read_tokens: tokens}), do: %{"input_tokens" => tokens}
  defp cache_read(_measurements), do: nil

  @doc "Encodes a call's cost as whole micro-dollars. Returns `nil` if it isn't priced."
  @spec cost(map(), String.t()) :: map() | nil
  def cost(%{usd: usd}, source), do: %{"micro_usd" => round(usd * 1_000_000), "source" => source}
  def cost(_measurements, _source), do: nil

  @doc "Encodes who did something."
  @spec principal(Principal.t() | nil) :: map() | nil
  def principal(nil), do: nil

  def principal(%Principal{id: id, attributes: attributes}),
    do: put(%{"id" => id}, "name", attributes[:name])

  @doc """
  Encodes the scope's actor, which sent a message for its sender. The result is one of
  `%{"channel" => name}`, `%{"agent" => id}`, `%{"app" => token_id}` or
  `%{"declaration" => name}`.
  """
  @spec encode_actor(Wardrik.Scope.actor() | nil) :: map() | nil
  def encode_actor(nil), do: nil
  def encode_actor({kind, name}), do: %{Atom.to_string(kind) => name}

  @doc """
  Encodes any term as JSON. Maps get string keys, atoms become strings and structs become maps.
  Content parts are encoded as in a message, so an image has its type but not its data.
  """
  @spec json(term()) :: term()
  def json(%Principal{} = principal), do: principal(principal)
  def json(%DateTime{} = time), do: DateTime.to_iso8601(time)

  def json(%{__struct__: _module} = struct) do
    struct
    |> Map.from_struct()
    |> json()
  end

  def json(%{} = map), do: Map.new(map, fn {key, value} -> {json_key(key), json(value)} end)
  def json([%ContentPart{} | _parts] = parts), do: Enum.flat_map(parts, &part/1)
  def json(list) when is_list(list), do: Enum.map(list, &json/1)
  def json(value) when is_boolean(value) or is_nil(value), do: value
  def json(value) when is_atom(value), do: Atom.to_string(value)
  def json(value) when is_binary(value) or is_number(value), do: value
  def json(value), do: inspect(value)

  @doc """
  Puts `value` under `key`, cut to fit in 64 KiB of JSON.

  A value over 64 KiB keeps its shape: each string longer than 60 KiB is cut, then each longer than
  32 KiB, 8 KiB, 2 KiB and 512 bytes, until the value fits. Short fields are kept whole. When even
  that doesn't fit, such as a very long list, the value becomes its JSON cut to 64 KiB. Either
  way, `"truncated"` is set.
  """
  @spec put_capped(map(), String.t(), term()) :: map()
  def put_capped(map, key, value) do
    json = json(value)

    if fits?(json) do
      Map.put(map, key, json)
    else
      shortened = shorten(json)

      map
      |> Map.put(key, shortened)
      |> Map.put("truncated", true)
    end
  end

  defp shorten(json) do
    case Enum.find(@string_limits, &fits_when_cut?(json, &1)) do
      nil -> cut_encoded(json)
      limit -> cut_strings(json, limit)
    end
  end

  defp fits_when_cut?(json, limit) do
    json
    |> cut_strings(limit)
    |> fits?()
  end

  defp fits?(json) do
    encoded = JSON.encode!(json)
    byte_size(encoded) <= @limit
  end

  defp cut_strings(%{} = map, limit),
    do: Map.new(map, fn {key, value} -> {key, cut_strings(value, limit)} end)

  defp cut_strings(list, limit) when is_list(list), do: Enum.map(list, &cut_strings(&1, limit))
  defp cut_strings(text, limit) when is_binary(text), do: String.byte_slice(text, 0, limit)
  defp cut_strings(value, _limit), do: value

  defp cut_encoded(json) do
    json
    |> JSON.encode!()
    |> String.byte_slice(0, @limit)
  end

  @doc "Puts `value` under `key`, unless it's `nil`."
  @spec put(map(), String.t(), term()) :: map()
  def put(map, _key, nil), do: map
  def put(map, key, value), do: Map.put(map, key, value)

  defp parts(%ReqLLM.Message{role: :tool, tool_call_id: id} = message),
    do: [put_capped(%{"type" => "tool_call_response", "id" => id}, "response", text(message))]

  defp parts(%ReqLLM.Message{content: content, tool_calls: calls}),
    do: Enum.flat_map(content, &part/1) ++ Enum.map(calls || [], &tool_call/1)

  defp part(%ContentPart{type: :text, text: text}), do: [text_part("text", text)]
  defp part(%ContentPart{type: :thinking, text: text}), do: [text_part("reasoning", text)]
  defp part(%ContentPart{type: :image_url, url: url}), do: [uri(url, "image")]
  defp part(%ContentPart{type: :video_url, url: url}), do: [uri(url, "video")]

  defp part(%ContentPart{type: :file, file_id: id} = part) when is_binary(id),
    do: [
      put(
        %{"type" => "file", "modality" => "document", "file_id" => id},
        "mime_type",
        part.media_type
      )
    ]

  defp part(%ContentPart{type: type} = part) when type in [:image, :file],
    do: [put(%{"type" => "blob", "modality" => modality(type)}, "mime_type", part.media_type)]

  defp part(_provider_block), do: []

  defp tool_call(call) do
    put_capped(
      %{"type" => "tool_call", "id" => call.id, "name" => ReqLLM.ToolCall.name(call)},
      "arguments",
      ReqLLM.ToolCall.args_map(call)
    )
  end

  defp text_part(type, text), do: put_capped(%{"type" => type}, "content", text)

  defp uri(url, modality), do: %{"type" => "uri", "modality" => modality, "uri" => url}

  defp modality(:image), do: "image"
  defp modality(:file), do: "document"

  defp text(%ReqLLM.Message{content: content}),
    do: Enum.map_join(content, fn part -> part.text || "" end)

  defp encode_tagged(tag, reason) when is_atom(tag) and not is_nil(tag),
    do: %{"type" => Atom.to_string(tag), "message" => Reason.message(reason)}

  defp encode_tagged(_tag, reason), do: %{"type" => "error", "message" => Reason.message(reason)}

  defp json_key(key) when is_atom(key), do: Atom.to_string(key)
  defp json_key(key), do: to_string(key)

  defp short_name(module) do
    module
    |> Module.split()
    |> List.last()
  end
end
