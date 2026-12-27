defmodule WardrikDiscord.Waiting do
  @moduledoc """
  Lays out the calls an agent waits on, one Discord message for each call.

    * Each message shows the call's tool, question and arguments, with Approve and Deny, and
      buttons that approve or deny with a note.
    * A call waiting on a sign-in has Show link and Deny instead.
    * A call that asks for a phrase has an Approve that opens a form, where the person types the
      phrase.
    * Each button carries a key to the agent, conversation, call and who asked, kept by
      `WardrikDiscord.Payloads`, for `WardrikDiscord.Answers`.
  """

  alias Wardrik.Chat.Waiting
  alias Wardrik.Chat.Workspace
  alias WardrikDiscord.Components
  alias WardrikDiscord.Payloads
  alias WardrikDiscord.Text

  @max_arguments 1_200

  @doc """
  Returns a message for each of `calls`. `heading` starts the first one, such as who is waiting.
  """
  @spec messages(Workspace.t(), [Waiting.t()], heading: String.t()) :: [map()]
  def messages(workspace, calls, opts) do
    heading = Keyword.fetch!(opts, :heading)

    calls
    |> Enum.map(&build_message(workspace, &1))
    |> List.update_at(0, &Map.update!(&1, :content, fn content -> heading <> "\n" <> content end))
  end

  @doc """
  Returns what `calls` ask for, in words.

      WardrikDiscord.Waiting.describe_asks(calls)
      #=> "approve `echo` and sign in for `mail`"
  """
  @spec describe_asks([Waiting.t()]) :: String.t()
  def describe_asks(calls), do: Enum.map_join(calls, " and ", &describe_ask/1)

  defp describe_ask(%Waiting{interrupt: %{reason: :authorization, name: name}}),
    do: "sign in for " <> Text.code(name)

  defp describe_ask(%Waiting{interrupt: %{name: name}}),
    do: "approve " <> Text.code(name || "the model")

  defp build_message(workspace, %Waiting{interrupt: interrupt} = waiting) do
    payload = %{
      "g" => waiting.agent,
      "c" => waiting.conversation,
      "i" => interrupt.id,
      "a" => waiting.asked_by,
      "n" => interrupt.name || "the model"
    }

    key = Payloads.put(workspace, put_phrase(payload, interrupt))

    buttons = build_buttons(interrupt, key)
    %{content: describe_call(waiting), components: [Components.row(buttons)]}
  end

  defp put_phrase(payload, %{reason: :tool_challenge, phrase: phrase}),
    do: Map.put(payload, "p", phrase)

  defp put_phrase(payload, _interrupt), do: payload

  defp describe_call(%Waiting{interrupt: interrupt, arguments: arguments}) do
    [
      Text.code(interrupt.name || "the model") <> "  " <> Text.escape(interrupt.message),
      warn_outside(interrupt.labels),
      show(arguments)
    ]
    |> Enum.reject(&(&1 == ""))
    |> Enum.join("\n")
  end

  defp warn_outside(labels) when is_list(labels) do
    if "outside" in labels,
      do: "*It has read content from outside, which may be what asked for this.*",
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

  defp build_buttons(%{reason: :authorization}, key),
    do: [
      Components.button("Show link", "wardrik_link:" <> key, :primary),
      Components.button("Deny", "wardrik_deny:" <> key, :danger)
    ]

  defp build_buttons(%{reason: :tool_challenge}, key),
    do: [
      Components.button("Approve", "wardrik_approve_phrase:" <> key, :success),
      Components.button("Deny", "wardrik_deny:" <> key, :danger),
      Components.button("Deny with a note", "wardrik_deny_note:" <> key, :secondary)
    ]

  defp build_buttons(_interrupt, key),
    do: [
      Components.button("Approve", "wardrik_approve:" <> key, :success),
      Components.button("Deny", "wardrik_deny:" <> key, :danger),
      Components.button("Approve with a note", "wardrik_approve_note:" <> key, :secondary),
      Components.button("Deny with a note", "wardrik_deny_note:" <> key, :secondary)
    ]
end
