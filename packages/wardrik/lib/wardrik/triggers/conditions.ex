defmodule Wardrik.Triggers.Conditions do
  @moduledoc false

  alias Wardrik.Policy.Condition

  @name ~r/\A[A-Za-z_][A-Za-z0-9_-]*\z/

  @doc """
  Rewrites a webhook's `when` from conditions as a policy writes them into an expression on
  `event`. Takes one text or a list of them, any of which matches.

      Conditions.rewrite(["action = completed, run.conclusion = failure", "action = requested"])
      #=> {:ok, "(event.action == 'completed' && event.run.conclusion == 'failure') || event.action == 'requested'"}

  A value with `*` becomes `startsWith`, `endsWith` or `contains`, and `*` alone becomes
  `!= null`. Returns `:error` if a text isn't conditions.
  """
  @spec rewrite(String.t() | [String.t()]) :: {:ok, String.t()} | :error
  def rewrite(text) when is_binary(text), do: rewrite([text])

  def rewrite(texts) when is_list(texts) do
    texts
    |> Enum.map(&rewrite_all/1)
    |> join_any()
  end

  def rewrite(_when), do: :error

  @doc """
  Returns trigger `fields` with its webhook's `when` rewritten by `rewrite/1`, for triggers stored
  before `when` was an expression.
  """
  @spec rewrite_trigger(map()) :: map()
  def rewrite_trigger(%{"webhook" => %{"when" => old} = webhook} = fields) do
    {:ok, expression} = rewrite(old)
    %{fields | "webhook" => %{webhook | "when" => expression}}
  end

  def rewrite_trigger(fields), do: fields

  defp join_any(rewritten) do
    if Enum.all?(rewritten, &match?({:ok, _text}, &1)),
      do: {:ok, Enum.map_join(rewritten, " || ", &group(&1, length(rewritten)))},
      else: :error
  end

  defp group({:ok, {text, 1}}, _count), do: text
  defp group({:ok, {text, _several}}, 1), do: text
  defp group({:ok, {text, _several}}, _count), do: "(#{text})"

  defp rewrite_all(text) when is_binary(text) do
    case Condition.parse(text) do
      {:ok, conditions} -> {:ok, join_conditions(conditions)}
      _resource_or_error -> :error
    end
  end

  defp rewrite_all(_text), do: :error

  defp join_conditions(conditions) do
    expressions = Enum.map(conditions, &rewrite_condition/1)
    {Enum.join(expressions, " && "), length(expressions)}
  end

  defp rewrite_condition(%Condition{path: path, test: test}) do
    subject = write_path(path)
    write_test(subject, test)
  end

  defp write_path(path), do: Enum.reduce(path, "event", &append_key/2)

  defp append_key(key, subject) do
    if Regex.match?(@name, key), do: "#{subject}.#{key}", else: "#{subject}[#{quote_text(key)}]"
  end

  defp write_test(subject, {:is, glob, number}), do: write_match(subject, glob, number)
  defp write_test(subject, {:is_not, glob, number}), do: write_mismatch(subject, glob, number)
  defp write_test(subject, {:gt, number}), do: "#{subject} > #{number}"
  defp write_test(subject, {:ge, number}), do: "#{subject} >= #{number}"
  defp write_test(subject, {:lt, number}), do: "#{subject} < #{number}"
  defp write_test(subject, {:le, number}), do: "#{subject} <= #{number}"

  defp write_match(subject, _glob, number) when is_number(number), do: "#{subject} == #{number}"
  defp write_match(subject, [whole], nil), do: "#{subject} == #{quote_text(whole)}"
  defp write_match(subject, ["", ""], nil), do: "#{subject} != null"
  defp write_match(subject, parts, nil), do: write_glob(subject, parts)

  defp write_mismatch(subject, _glob, number) when is_number(number),
    do: "#{subject} != #{number}"

  defp write_mismatch(subject, [whole], nil), do: "#{subject} != #{quote_text(whole)}"
  defp write_mismatch(subject, ["", ""], nil), do: "#{subject} == null"
  defp write_mismatch(subject, parts, nil), do: "!(#{write_glob(subject, parts)})"

  defp write_glob(subject, [first | rest]) do
    {middle, [last]} = Enum.split(rest, -1)
    starts = write_starts(subject, first)
    contains = for part <- middle, part != "", do: "contains(#{subject}, #{quote_text(part)})"
    ends = write_ends(subject, last)

    tests = starts ++ contains ++ ends
    join_tests(subject, tests)
  end

  defp join_tests(subject, []), do: "#{subject} != null"
  defp join_tests(_subject, tests), do: Enum.join(tests, " && ")

  defp write_starts(_subject, ""), do: []
  defp write_starts(subject, first), do: ["startsWith(#{subject}, #{quote_text(first)})"]

  defp write_ends(_subject, ""), do: []
  defp write_ends(subject, last), do: ["endsWith(#{subject}, #{quote_text(last)})"]

  defp quote_text(text), do: "'" <> String.replace(text, "'", "''") <> "'"
end
