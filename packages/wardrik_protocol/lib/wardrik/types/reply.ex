defmodule Wardrik.Reply do
  @moduledoc """
  An agent's answer: its `text`, the `message` it answers, and the `run` that wrote it.

  An agent answers `NO_REPLY` when a run finds nothing worth a reply. It notifies none of its
  notify targets.
  """

  @enforce_keys [:message, :run, :text]
  defstruct [:message, :run, :text]

  @type t() :: %__MODULE__{message: String.t(), run: String.t(), text: String.t()}

  @doc """
  Returns the answer in `messages`, as a `wardrik.run.completed` event's data holds them.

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
  Returns `true` if `text` is `NO_REPLY`, alone, even in code or bold.

      Wardrik.Reply.quiet?("`NO_REPLY`")
      #=> true
  """
  @spec quiet?(String.t()) :: boolean()
  def quiet?(text), do: Regex.match?(~r/\A[\s`*.]*NO_REPLY[\s`*.]*\z/, text)

  defp read_text(message) do
    message
    |> Map.get("parts", [])
    |> Enum.filter(&(&1["type"] == "text"))
    |> Enum.map_join(& &1["content"])
  end
end
