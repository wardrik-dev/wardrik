defmodule WardrikTelegram.Waiting do
  @moduledoc """
  Lays out the calls an agent waits on, one Telegram message for each call.

    * Each message shows the call's tool, question and arguments, with Approve and Deny, and
      buttons that approve or deny with a note.
    * A call waiting on a sign-in has Show link and Deny instead.
    * A call that asks for a phrase has an Approve that asks the person to reply with the phrase.
    * Each button carries a key to the agent, conversation, call and who asked, and to the
      message's text, kept by `WardrikTelegram.Payloads`, for `WardrikTelegram.Answers`.
  """

  alias Wardrik.Chat.Waiting
  alias Wardrik.Chat.Workspace
  alias WardrikTelegram.Keyboard
  alias WardrikTelegram.Payloads
  alias WardrikTelegram.Text

  @max_arguments 1_200
  @max_question 1_200

  @doc """
  Returns a message for each of `calls`. `heading` starts the first one, such as who is waiting.
  It is HTML.
  """
  @spec messages(Workspace.t(), [Waiting.t()], heading: String.t()) :: [map()]
  def messages(workspace, [first | rest], opts) do
    heading = Keyword.fetch!(opts, :heading)
    text = heading <> "\n\n" <> describe_call(first)

    [
      build_message(workspace, first, text)
      | Enum.map(rest, &build_message(workspace, &1, describe_call(&1)))
    ]
  end

  @doc """
  Returns what `calls` ask for, in HTML.

      WardrikTelegram.Waiting.describe_asks(calls)
      #=> "approve <code>echo</code> and sign in for <code>mail</code>"
  """
  @spec describe_asks([Waiting.t()]) :: String.t()
  def describe_asks(calls), do: Enum.map_join(calls, " and ", &describe_ask/1)

  defp describe_ask(%Waiting{interrupt: %{reason: :authorization, name: name}}),
    do: "sign in for " <> Text.code(name)

  defp describe_ask(%Waiting{interrupt: %{name: name}}),
    do: "approve " <> Text.code(name || "the model")

  defp build_message(workspace, %Waiting{interrupt: interrupt} = waiting, text) do
    payload = %{
      "g" => waiting.agent,
      "c" => waiting.conversation,
      "i" => interrupt.id,
      "a" => waiting.asked_by,
      "n" => interrupt.name || "the model",
      "t" => text
    }

    key = Payloads.put(workspace, put_phrase(payload, interrupt))
    Keyboard.message(text, build_rows(interrupt, key))
  end

  defp put_phrase(payload, %{reason: :tool_challenge, phrase: phrase}),
    do: Map.put(payload, "p", phrase)

  defp put_phrase(payload, _interrupt), do: payload

  defp describe_call(%Waiting{interrupt: interrupt, arguments: arguments}) do
    question =
      interrupt.message
      |> Text.clip(@max_question)
      |> Text.escape()

    [
      Text.code(interrupt.name || "the model") <> "  " <> question,
      warn_outside(interrupt.labels),
      show(arguments)
    ]
    |> Enum.reject(&(&1 == ""))
    |> Enum.join("\n")
  end

  defp warn_outside(labels) when is_list(labels) do
    if "outside" in labels,
      do: "<i>It has read content from outside, which may be what asked for this.</i>",
      else: ""
  end

  defp warn_outside(_labels), do: ""

  defp show(nil), do: ""

  defp show(arguments) do
    arguments
    |> JSON.encode!()
    |> Text.clip(@max_arguments)
    |> Text.code_block()
  end

  defp build_rows(%{reason: :authorization}, key),
    do: [
      [
        Keyboard.button("Show link", "wardrik_link:" <> key, :primary),
        Keyboard.button("Deny", "wardrik_deny:" <> key, :danger)
      ]
    ]

  defp build_rows(%{reason: :tool_challenge}, key),
    do: [
      [
        Keyboard.button("Approve", "wardrik_approve_phrase:" <> key, :success),
        Keyboard.button("Deny", "wardrik_deny:" <> key, :danger)
      ],
      [Keyboard.button("Deny with a note", "wardrik_deny_note:" <> key)]
    ]

  defp build_rows(_interrupt, key),
    do: [
      [
        Keyboard.button("Approve", "wardrik_approve:" <> key, :success),
        Keyboard.button("Deny", "wardrik_deny:" <> key, :danger)
      ],
      [
        Keyboard.button("Approve with a note", "wardrik_approve_note:" <> key),
        Keyboard.button("Deny with a note", "wardrik_deny_note:" <> key)
      ]
    ]
end
