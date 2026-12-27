defmodule WardrikSlack.Waiting do
  @moduledoc """
  Lays out the calls an agent waits on as one Slack message.

    * Each call shows its tool, question and arguments, a note box, and Approve and Deny.
    * A call that asks for a phrase also has a box where the person types the phrase.
    * A call waiting on a sign-in has Show link instead.
    * Each button's value holds the agent, conversation, call and who asked, for
      `WardrikSlack.Answers`. Only the bot can change its own messages.
  """

  alias Wardrik.Chat.Waiting
  alias WardrikSlack.Blocks

  @note "wardrik-note:"
  @phrase "wardrik-phrase:"
  @max_arguments 1_500

  @doc "Returns the message that asks about `calls`."
  @spec message([Waiting.t()]) :: %{text: String.t(), blocks: [map()]}
  def message(calls) do
    text = "Waiting for someone to #{describe_asks(calls)}."
    %{text: text, blocks: [Blocks.section(text) | calls_blocks(calls)]}
  end

  @doc "Returns the blocks for `calls`, each with its question and buttons."
  @spec calls_blocks([Waiting.t()]) :: [map()]
  def calls_blocks(calls), do: Enum.flat_map(calls, &blocks/1)

  @doc """
  Returns what `calls` ask for, in words.

      WardrikSlack.Waiting.describe_asks(calls)
      #=> "approve `echo` and sign in for `mail`"
  """
  @spec describe_asks([Waiting.t()]) :: String.t()
  def describe_asks(calls), do: Enum.map_join(calls, " and ", &ask/1)

  @doc "Returns the block ID of the note box for the call `id`."
  @spec note_block(String.t()) :: String.t()
  def note_block(id), do: @note <> id

  @doc "Returns the block ID of the phrase box for the call `id`."
  @spec phrase_block(String.t()) :: String.t()
  def phrase_block(id), do: @phrase <> id

  @doc "Returns the block ID of the buttons for the call `id`."
  @spec buttons_block(String.t()) :: String.t()
  def buttons_block(id), do: "wardrik:" <> id

  defp ask(%Waiting{interrupt: %{reason: :authorization, name: name}}),
    do: "sign in for `#{Blocks.escape(name)}`"

  defp ask(%Waiting{interrupt: %{name: name}}),
    do: "approve `#{Blocks.escape(name || "the model")}`"

  defp blocks(%Waiting{interrupt: interrupt} = waiting) do
    value =
      JSON.encode!(%{
        g: waiting.agent,
        c: waiting.conversation,
        i: interrupt.id,
        a: waiting.asked_by,
        n: interrupt.name || "the model"
      })

    block_id = buttons_block(interrupt.id)

    [question(waiting)] ++
      phrase_box(interrupt) ++
      note_box(interrupt) ++
      [Blocks.actions(block_id, buttons(interrupt, value))]
  end

  defp question(%Waiting{interrupt: interrupt, arguments: arguments}) do
    lines = [
      "`#{Blocks.escape(interrupt.name || "the model")}`  #{Blocks.escape(interrupt.message)}",
      read(interrupt.labels),
      show(arguments)
    ]

    lines
    |> Enum.reject(&(&1 == ""))
    |> Enum.join("\n")
    |> Blocks.section()
  end

  defp read(labels) when is_list(labels) do
    if "outside" in labels,
      do: "_It has read content from outside, which may be what asked for this._",
      else: ""
  end

  defp read(_labels), do: ""

  defp show(nil), do: ""

  defp show(arguments) do
    shown =
      arguments
      |> JSON.encode!()
      |> Blocks.clip(@max_arguments)
      |> Blocks.escape()

    "```#{shown}```"
  end

  defp phrase_box(%{reason: :tool_challenge, id: id, phrase: phrase}) do
    element = %{type: "plain_text_input", action_id: "phrase"}
    [build_box(phrase_block(id), "Type #{phrase} to approve", element)]
  end

  defp phrase_box(_interrupt), do: []

  defp note_box(%{reason: :authorization}), do: []

  defp note_box(interrupt) do
    element = %{type: "plain_text_input", action_id: "note", multiline: true}

    [
      build_box(
        note_block(interrupt.id),
        "A note for the agent, sent with either button",
        element
      )
    ]
  end

  defp build_box(block_id, label, element),
    do: %{
      type: "input",
      block_id: block_id,
      optional: true,
      label: Blocks.plain(label),
      element: element
    }

  defp buttons(%{reason: :authorization}, value),
    do: [
      Blocks.button("Show link", action_id: "wardrik_link", value: value, style: "primary"),
      Blocks.button("Deny", action_id: "wardrik_deny", value: value, style: "danger")
    ]

  defp buttons(_interrupt, value),
    do: [
      Blocks.button("Approve", action_id: "wardrik_approve", value: value, style: "primary"),
      Blocks.button("Deny", action_id: "wardrik_deny", value: value, style: "danger")
    ]
end
