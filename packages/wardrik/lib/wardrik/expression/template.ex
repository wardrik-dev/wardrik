defmodule Wardrik.Expression.Template do
  @moduledoc """
  Text with expressions in it, written as `${{ }}`: `"Fix issue ${{ event.issue.id }}."`

  The prompts and other values of a `Wardrik.Workflow` are templates. `Wardrik.Expression`
  describes what goes between the braces, and [Run workflows](workflows.md) shows them in use.

      {:ok, template} = Wardrik.Expression.Template.parse("Fix ${{ event.issue.id }}.", ["event"])
      {:ok, "Fix 42."} = Wardrik.Expression.Template.render(template, %{"event" => %{"issue" => %{"id" => 42}}})

  `Wardrik.Expression.to_text/1` writes each expression's value into the text: `null`
  as nothing, and a list or map as JSON. Text without `${{` is kept as it is.
  """

  alias Wardrik.Expression

  @enforce_keys [:text, :parts]
  defstruct [:text, :parts]

  @type t() :: %__MODULE__{text: String.t(), parts: [String.t() | Expression.t()]}

  @doc """
  Reads `text`, whose expressions may name `contexts`.

  Returns `{:error, message}` when an expression doesn't read, or a `${{` has no `}}`.
  """
  @spec parse(String.t(), [String.t()]) :: {:ok, t()} | {:error, String.t()}
  def parse(text, contexts) when is_binary(text) do
    with {:ok, parts} <- read_parts(text, contexts, []),
         do: {:ok, %__MODULE__{text: text, parts: parts}}
  end

  @doc """
  Returns the template's text with each expression's value in its place.

  Returns `{:error, message}` when an expression's function can't run.
  """
  @spec render(t(), Expression.contexts()) :: {:ok, String.t()} | {:error, String.t()}
  def render(%__MODULE__{parts: parts}, contexts) do
    parts
    |> Enum.reduce_while({:ok, []}, fn part, {:ok, pieces} ->
      case render_part(part, contexts) do
        {:ok, piece} -> {:cont, {:ok, [piece | pieces]}}
        error -> {:halt, error}
      end
    end)
    |> join_pieces()
  end

  @doc """
  Returns the template's value. A template that is one expression and nothing else gives the
  expression's value as it is, such as a number or a map. Any other template gives its text.

      {:ok, template} = Wardrik.Expression.Template.parse("${{ event.issue }}", ["event"])
      {:ok, %{"id" => 42}} = Wardrik.Expression.Template.evaluate(template, %{"event" => %{"issue" => %{"id" => 42}}})
  """
  @spec evaluate(t(), Expression.contexts()) :: {:ok, term()} | {:error, String.t()}
  def evaluate(%__MODULE__{parts: parts} = template, contexts) do
    case Enum.reject(parts, &(&1 == "")) do
      [%Expression{} = expression] -> Expression.evaluate(expression, contexts)
      _text -> render(template, contexts)
    end
  end

  @doc "Returns the names that the template's expressions read from the context `context`."
  @spec properties(t(), String.t()) :: [String.t()]
  def properties(%__MODULE__{parts: parts}, context) do
    parts
    |> Enum.flat_map(&find_properties(&1, context))
    |> Enum.uniq()
  end

  defp find_properties(%Expression{} = expression, context),
    do: Expression.properties(expression, context)

  defp find_properties(_text, _context), do: []

  defp join_pieces({:ok, pieces}) do
    text =
      pieces
      |> Enum.reverse()
      |> IO.iodata_to_binary()

    {:ok, text}
  end

  defp join_pieces(error), do: error

  defp render_part(text, _contexts) when is_binary(text), do: {:ok, text}

  defp render_part(%Expression{} = expression, contexts) do
    with {:ok, value} <- Expression.evaluate(expression, contexts),
         do: {:ok, Expression.to_text(value)}
  end

  defp read_parts("", _contexts, parts), do: {:ok, Enum.reverse(parts)}

  defp read_parts(text, contexts, parts) do
    case String.split(text, "${{", parts: 2) do
      [rest] -> {:ok, Enum.reverse([rest | parts])}
      [before, rest] -> read_expression(rest, contexts, [before | parts])
    end
  end

  defp read_expression(text, contexts, parts) do
    case String.split(text, "}}", parts: 2) do
      [_unclosed] -> {:error, "a ${{ has no }} after it"}
      [source, rest] -> add_expression(source, rest, contexts, parts)
    end
  end

  defp add_expression(source, rest, contexts, parts) do
    with {:ok, expression} <- Expression.parse(source, contexts),
         do: read_parts(rest, contexts, [expression | parts])
  end
end
