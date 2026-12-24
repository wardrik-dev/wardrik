defmodule WardrikDiscord.Components do
  @moduledoc """
  Builds the buttons and menus of Wardrik's Discord messages.

  A message holds at most five rows, and a row at most five buttons or one menu. A button's label
  holds at most 80 characters, and its `custom_id` at most 100.
  """

  alias WardrikDiscord.Text

  @styles %{primary: 1, secondary: 2, success: 3, danger: 4}
  @label 80

  @doc "Returns a row of `components`, such as buttons."
  @spec row([map()]) :: map()
  def row(components), do: %{type: 1, components: components}

  @doc """
  Returns a button labelled `label` that sends `custom_id` when pressed.

      Components.button("Approve", "wardrik_approve:k3y", :success)

  `style` is `:primary`, `:secondary`, `:success` or `:danger`.
  """
  @spec button(String.t(), String.t(), :primary | :secondary | :success | :danger) :: map()
  def button(label, custom_id, style),
    do: %{
      type: 2,
      style: Map.fetch!(@styles, style),
      label: Text.clip(label, @label),
      custom_id: custom_id
    }

  @doc "Returns a button that opens `url`."
  @spec link(String.t(), String.t()) :: map()
  def link(label, url), do: %{type: 2, style: 5, label: Text.clip(label, @label), url: url}

  @doc """
  Returns a menu that sends `custom_id` with the chosen option's value. Each option is
  `{label, value}`. Discord shows at most 25.
  """
  @spec menu(String.t(), [{String.t(), String.t()}], placeholder: String.t()) :: map()
  def menu(custom_id, options, opts) do
    %{
      type: 3,
      custom_id: custom_id,
      placeholder: Keyword.fetch!(opts, :placeholder),
      options:
        options
        |> Enum.take(25)
        |> Enum.map(fn {label, value} -> %{label: Text.clip(label, 100), value: value} end)
    }
  end
end
