defmodule WardrikCore.Stored.Message do
  @moduledoc false

  # Keeps a conversation's messages as JSON that reads back the same, so the model is sent the
  # same request after a restart. Parts have the protocol's names: `text`,
  # `reasoning`, `uri`, `blob`, `file`, and `provider_block` for a provider's own. What a
  # provider attaches, such as a thought signature, is kept with `WardrikCore.Stored.Term`.

  alias ReqLLM.Message
  alias ReqLLM.Message.ContentPart
  alias ReqLLM.Message.ReasoningDetails
  alias Wardrik.Principal
  alias WardrikCore.ContentBlocks
  alias WardrikCore.Stored.Term

  @roles %{"user" => :user, "assistant" => :assistant, "system" => :system, "tool" => :tool}

  @parts %{
    text: {"text", nil},
    thinking: {"reasoning", nil},
    image_url: {"uri", "image"},
    video_url: {"uri", "video"},
    image: {"blob", "image"},
    file: {"file", nil},
    provider_block: {"provider_block", nil}
  }
  @part_types Map.new(@parts, fn {type, named} -> {named, type} end)

  @spec dump([Message.t()]) :: [Wardrik.Format.json()]
  def dump(messages) when is_list(messages), do: Enum.map(messages, &dump_message/1)

  @doc "Reads messages back. Throws `{:unreadable, reason}` for a message it can't read."
  @spec load_messages([Wardrik.Format.json()]) :: [Message.t()]
  def load_messages(messages) when is_list(messages), do: Enum.map(messages, &read_message/1)

  @spec principal(Principal.t()) :: Wardrik.Format.json()
  def principal(%Principal{id: id, attributes: attributes}),
    do: %{"id" => id, "attributes" => Term.dump(attributes)}

  @spec read_principal(Wardrik.Format.json()) :: Principal.t()
  def read_principal(%{"id" => id, "attributes" => attributes}),
    do: %Principal{id: id, attributes: Term.load_or_throw(attributes)}

  @spec part(ContentPart.t()) :: Wardrik.Format.json()
  def part(%ContentPart{} = part) do
    {type, modality} = Map.fetch!(@parts, part.type)

    %{"type" => type}
    |> put("modality", modality)
    |> put("content", part.text)
    |> put("uri", part.url)
    |> put("data", part.data && Term.dump(part.data))
    |> put("file_id", part.file_id)
    |> put("mime_type", part.media_type)
    |> put("filename", part.filename)
    |> put_map("metadata", part.metadata)
  end

  @spec read_part(Wardrik.Format.json()) :: ContentPart.t()
  def read_part(%{"type" => type} = part) do
    metadata = Map.get(part, "metadata", %{})

    %ContentPart{
      type: part_type(type, part["modality"]),
      text: part["content"],
      url: part["uri"],
      data: part["data"] && Term.load_or_throw(part["data"]),
      file_id: part["file_id"],
      media_type: part["mime_type"],
      filename: part["filename"],
      metadata: Term.load_or_throw(metadata)
    }
  end

  defp dump_message(message) do
    message
    |> ContentBlocks.drop_snapshot()
    |> message()
  end

  defp message(%Message{} = message) do
    %{"role" => Atom.to_string(message.role), "parts" => Enum.map(message.content, &part/1)}
    |> put("name", message.name)
    |> put("tool_call_id", message.tool_call_id)
    |> put("tool_calls", message.tool_calls && Enum.map(message.tool_calls, &tool_call/1))
    |> put(
      "reasoning",
      message.reasoning_details && Enum.map(message.reasoning_details, &reasoning/1)
    )
    |> put_metadata(message.metadata)
  end

  defp read_message(%{"role" => role, "parts" => parts} = message) do
    read = %Message{
      role: Map.fetch!(@roles, role),
      content: Enum.map(parts, &read_part/1),
      name: message["name"],
      tool_call_id: message["tool_call_id"],
      tool_calls: message["tool_calls"] && Enum.map(message["tool_calls"], &read_tool_call/1),
      reasoning_details:
        message["reasoning"] && Enum.map(message["reasoning"], &read_reasoning/1),
      metadata: read_metadata(Map.get(message, "metadata", %{}))
    }

    read
    |> WardrikCore.Reasoning.join()
    |> ContentBlocks.add_snapshot()
  end

  defp part_type(type, modality) do
    case Map.fetch(@part_types, {type, modality}) do
      {:ok, type} -> type
      :error -> throw({:unreadable, "it holds a #{type} part this release doesn't read"})
    end
  end

  defp tool_call(%ReqLLM.ToolCall{id: id, type: type, function: function}),
    do: %{"id" => id, "type" => type, "function" => Term.dump(function)}

  defp read_tool_call(%{"id" => id, "type" => type, "function" => function}),
    do: %ReqLLM.ToolCall{id: id, type: type, function: Term.load_or_throw(function)}

  defp reasoning(%ReasoningDetails{} = details) do
    %{
      "text" => details.text,
      "signature" => details.signature,
      "encrypted" => details.encrypted?,
      "provider" => details.provider && Atom.to_string(details.provider),
      "format" => details.format,
      "index" => details.index,
      "provider_data" => Term.dump(details.provider_data)
    }
  end

  defp reasoning(details), do: %{"value" => Term.dump(details)}

  defp read_reasoning(%{"value" => details}), do: Term.load_or_throw(details)

  defp read_reasoning(details) do
    %ReasoningDetails{
      text: details["text"],
      signature: details["signature"],
      encrypted?: details["encrypted"],
      provider: details["provider"] && Term.atom!(details["provider"]),
      format: details["format"],
      index: details["index"],
      provider_data: Term.load_or_throw(details["provider_data"])
    }
  end

  # A message's own fields, and what a tool answered, are stored by name. Whatever a provider or
  # your app adds to the metadata is stored under "other" with `WardrikCore.Stored.Term`.
  @fields_stored_by_name [:id, :sent_at, :principal, :labels, :tool_output, :context, :notes]

  defp put_metadata(json, metadata) when metadata == %{}, do: json

  defp put_metadata(json, metadata) do
    {message_fields, added_fields} = Map.split(metadata, @fields_stored_by_name)
    sent_at = dump_time(message_fields[:sent_at])
    principal = dump_principal(message_fields[:principal])
    tool_output = dump_tool_output(message_fields[:tool_output])

    stored_metadata =
      %{}
      |> put("id", message_fields[:id])
      |> put("sent_at", sent_at)
      |> put("principal", principal)
      |> put("labels", message_fields[:labels])
      |> put("tool_output", tool_output)
      |> put("context", message_fields[:context])
      |> put("notes", message_fields[:notes])
      |> put_map("other", added_fields)

    Map.put(json, "metadata", stored_metadata)
  end

  defp read_metadata(stored_metadata) do
    {stored_added_fields, old_tool_output} =
      stored_metadata
      |> Map.get("other", %{})
      |> take_old_tool_output()

    sent_at = read_time(stored_metadata["sent_at"])
    principal = read_message_principal(stored_metadata["principal"])
    tool_output = Map.get(stored_metadata, "tool_output", old_tool_output)

    message_fields =
      [
        id: stored_metadata["id"],
        sent_at: sent_at,
        principal: principal,
        labels: stored_metadata["labels"],
        tool_output: tool_output,
        context: stored_metadata["context"],
        notes: stored_metadata["notes"]
      ]
      |> Enum.reject(fn {_key, value} -> is_nil(value) end)
      |> Map.new()

    stored_added_fields
    |> Term.load_or_throw()
    |> Map.merge(message_fields)
  end

  defp dump_time(nil), do: nil
  defp dump_time(time), do: DateTime.to_iso8601(time)

  defp read_time(nil), do: nil

  defp read_time(iso) do
    {:ok, time, _offset} = DateTime.from_iso8601(iso)
    time
  end

  defp dump_principal(nil), do: nil
  defp dump_principal(principal), do: principal(principal)

  defp read_message_principal(nil), do: nil
  defp read_message_principal(json), do: read_principal(json)

  # What a tool answered is shown to the model as JSON, and providers read it as JSON, so it's
  # stored as JSON. Kept with its atoms, it could name one a later release doesn't have, and the
  # agent couldn't load.
  defp dump_tool_output(nil), do: nil
  defp dump_tool_output(output), do: Term.json_round_trip(output)

  # Earlier releases stored what a tool answered under "other", with its atoms. Reads it with its
  # atoms as strings, which is how it's stored now, so an agent saved then loads.
  defp take_old_tool_output(%{"$atom_keys" => %{"tool_output" => stored_output} = fields}) do
    old_tool_output =
      stored_output
      |> Term.load_atoms_as_strings()
      |> Term.json_round_trip()

    remaining_fields = Map.delete(fields, "tool_output")
    {%{"$atom_keys" => remaining_fields}, old_tool_output}
  end

  defp take_old_tool_output(stored_added_fields), do: {stored_added_fields, nil}

  defp put(json, _key, nil), do: json
  defp put(json, key, value), do: Map.put(json, key, value)

  defp put_map(json, _key, map) when map == %{}, do: json
  defp put_map(json, key, map), do: Map.put(json, key, Term.dump(map))
end
