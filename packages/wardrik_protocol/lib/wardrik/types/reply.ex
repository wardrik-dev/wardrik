defmodule Wardrik.Reply do
  @moduledoc """
  An agent's answer: its `text`, the `message` it answers, and the `run` that wrote it.

  `Wardrik.Agent.reply/4` returns it. [Talk to agents](https://hexdocs.pm/wardrik/talking.html)
  shows this and the other ways to read an answer.

  An agent answers `NO_REPLY` when a run finds nothing worth a reply. Wardrik then notifies none
  of the agent's notify targets. See `quiet?/1`.
  """

  @enforce_keys [:message, :run, :text]
  defstruct [:message, :run, :text]

  @type t() :: %__MODULE__{message: String.t(), run: String.t(), text: String.t()}

  @doc """
  Returns the answer in `messages`, in the shape that a `wardrik.run.completed` event's data holds.

  A run can write text in more than one step, such as a note before each tool call. The answer is
  the text of the last assistant message that has text.
  """
  @spec text([map()]) :: String.t()
  def text(messages) do
    messages
    |> Enum.filter(&(&1["role"] == "assistant"))
    |> Enum.map(&read_text/1)
    |> Enum.reject(&(&1 == ""))
    |> List.last("")
  end

  @doc """
  Returns `true` if the last line of `text` is `NO_REPLY` and nothing else, even in code or bold.

  Models often write notes before they answer `NO_REPLY`, so the lines above it don't count.

      Wardrik.Reply.quiet?("`NO_REPLY`")
      #=> true

      Wardrik.Reply.quiet?("Nothing new in the feeds.\n\nNO_REPLY")
      #=> true

      Wardrik.Reply.quiet?("The site is down. NO_REPLY")
      #=> false
  """
  @spec quiet?(String.t()) :: boolean()
  def quiet?(text), do: Regex.match?(~r/^[ \t`*.]*NO_REPLY[\s`*.]*\z/m, text)

  defp read_text(message) do
    message
    |> Map.get("parts", [])
    |> Enum.filter(&(&1["type"] == "text"))
    |> Enum.map_join(& &1["content"])
  end
end
