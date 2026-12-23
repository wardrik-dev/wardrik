defmodule Wardrik.Credo.Check.NoProductNameInText do
  use Credo.Check,
    base_priority: :high,
    category: :warning,
    explanations: [
      check: ~S"""
      Text that people and models read never names the product, because a host may run it under
      a name of its own. Messages, errors, tool descriptions and prompts say "the deployment", or
      take the name the host gives.

          # names the product
          {:error, "#{name} is a notify target Wardrik starts with."}

          # says what it is
          {:error, "#{name} is a notify target that the deployment's configuration declares."}

      Docs (`@moduledoc`, `@doc`, `@typedoc` and options' `doc:`) may name it, and so may a module
      (`Wardrik.Scope`) or the `Wardrik-User` header.
      """
    ]

  @name ~r/\bWardrik\b(?![.-]\w)/
  @docs [:moduledoc, :doc, :typedoc, :shortdoc]

  @doc false
  @impl true
  def run(%SourceFile{} = source_file, params) do
    ctx = Context.build(source_file, params, __MODULE__)
    Credo.Code.prewalk(source_file, &walk/2, ctx).issues
  end

  defp walk({:@, _meta, [{attribute, _attribute_meta, _value}]}, ctx) when attribute in @docs,
    do: {nil, ctx}

  defp walk({:doc, _text}, ctx), do: {nil, ctx}

  defp walk({:<<>>, meta, parts} = ast, ctx) do
    text = Enum.map_join(parts, &render_part/1)
    {ast, check_text(ctx, meta, text)}
  end

  defp walk({_name, meta, args} = ast, ctx) when is_list(args) do
    ctx =
      args
      |> collect_texts()
      |> Enum.reduce(ctx, &check_text(&2, meta, &1))

    {ast, ctx}
  end

  defp walk(ast, ctx), do: {ast, ctx}

  defp render_part(part) when is_binary(part), do: part
  defp render_part(_interpolation), do: "_"

  defp collect_texts(text) when is_binary(text), do: [text]
  defp collect_texts({:doc, _text}), do: []
  defp collect_texts({key, value}), do: collect_texts([key, value])
  defp collect_texts(list) when is_list(list), do: Enum.flat_map(list, &collect_texts/1)
  defp collect_texts(_ast), do: []

  defp check_text(ctx, meta, text) do
    if Regex.match?(@name, text),
      do: Context.put_issue(ctx, issue_for(ctx, meta)),
      else: ctx
  end

  defp issue_for(ctx, meta) do
    format_issue(ctx,
      message: "Text that people or models read names the product. Say \"the deployment\".",
      trigger: "Wardrik",
      line_no: meta[:line]
    )
  end
end
