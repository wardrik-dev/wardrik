defmodule WardrikTelegram.Keyboard do
  @moduledoc """
  Builds the rows of buttons under the bot's messages.

  A button that's pressed sends its `data` back, at most 64 bytes. A phone shows about 30
  characters of a label that has a row to itself.
  """

  alias WardrikTelegram.Text

  @label 60

  @type button() :: map()

  @doc """
  Returns a button labelled `label` that sends `data` when pressed. `style` is `:primary`,
  `:success` or `:danger`.

      Keyboard.button("Approve", "wardrik_approve:k3y", :success)
  """
  @spec button(String.t(), String.t(), :primary | :success | :danger) :: button()
  def button(label, data, style) do
    label
    |> button(data)
    |> Map.put(:style, style)
  end

  @doc "Like `button/3`, in the app's own style."
  @spec button(String.t(), String.t()) :: button()
  def button(label, data), do: %{text: Text.clip(label, @label), callback_data: data}

  @doc "Returns a button that opens `url`."
  @spec link(String.t(), String.t()) :: button()
  def link(label, url), do: %{text: Text.clip(label, @label), url: url}

  @doc "Returns an HTML message of `text`, with `rows` of buttons under it."
  @spec message(String.t(), [[button()]]) :: map()
  def message(text, rows),
    do: %{
      text: text,
      parse_mode: "HTML",
      link_preview_options: %{is_disabled: true},
      reply_markup: markup(rows)
    }

  @doc "Returns `rows` of buttons in the shape that Telegram takes. No rows removes a message's buttons."
  @spec markup([[button() | map()]]) :: map()
  def markup(rows), do: %{inline_keyboard: rows}
end
