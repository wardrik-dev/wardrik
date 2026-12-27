defmodule Wardrik.Tool.Answer do
  @moduledoc false

  alias Wardrik.Context
  alias Wardrik.Resume
  alias Wardrik.ToolCall

  @spec approve?(Context.t(), module()) :: boolean()
  def approve?(
        %Context{
          step: {:tool_call, %ToolCall{id: id}},
          resume: %Resume{reason: %{__struct__: kind}, input: input}
        },
        kind
      )
      when is_map(input),
      do:
        input
        |> Map.get(id)
        |> approved?()

  def approve?(%Context{}, _kind), do: false

  @spec check(Context.t(), ToolCall.t(), module()) ::
          :run | {:error, String.t()} | {:park, struct()}
  def check(
        %Context{resume: %Resume{reason: %{__struct__: kind} = reason, input: input}},
        call,
        kind
      ),
      do:
        input
        |> read_answer(call)
        |> handle_answer(reason)

  def check(_context, _call, _kind), do: :run

  defp read_answer(input, %ToolCall{id: id}) when is_map(input), do: Map.get(input, id)
  defp read_answer(_input, _call), do: nil

  defp approved?(:approve), do: true
  defp approved?({:approve, _note}), do: true
  defp approved?(_answer), do: false

  defp handle_answer(:approve, _reason), do: :run
  defp handle_answer({:approve, _note}, _reason), do: :run
  defp handle_answer({:deny, reason}, _asked), do: {:error, reason}
  defp handle_answer(_unanswered, reason), do: {:park, reason}
end
