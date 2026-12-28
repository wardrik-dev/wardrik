defmodule WardrikWeb.WorkflowYaml do
  @moduledoc """
  Writes a workflow's definition as the YAML that a person would write by hand.

  A definition is saved as a map, which has no order. `write/1` puts the keys back in the order
  that workflow files use: the triggers come before the jobs, each job comes after the jobs that it
  needs, and a step's `id` and `name` come before what the step does. Keys that people name
  themselves, such as inputs and outputs, are sorted by name.
  """

  @workflow ["name", "run-name", "description", "on", "env", "concurrency", "jobs"]
  @input ["description", "type", "required", "default", "options"]
  @job [
    "name",
    "needs",
    "if",
    "runs-on",
    "timeout-minutes",
    "continue-on-error",
    "strategy",
    "env",
    "outputs",
    "steps",
    "send-back"
  ]
  @step [
    "id",
    "name",
    "if",
    "uses",
    "agent",
    "prompt",
    "working-directory",
    "run",
    "with",
    "env",
    "outputs",
    "timeout-minutes",
    "continue-on-error"
  ]
  @send_back ["to", "if", "feedback", "max-iterations"]

  @doc "Writes the workflow's fields as YAML."
  @spec write(map()) :: String.t()
  def write(fields) do
    fields
    |> write_map([])
    |> Enum.map_join(&(&1 <> "\n"))
  end

  @doc "Returns the names of the workflow's jobs, each after the jobs that it needs."
  @spec list_jobs(map()) :: [String.t()]
  def list_jobs(%{"jobs" => jobs}) when is_map(jobs) do
    jobs
    |> Enum.sort()
    |> place_jobs([])
  end

  def list_jobs(_fields), do: []

  defp place_jobs([], placed), do: placed

  defp place_jobs(jobs, placed) do
    case Enum.split_with(jobs, fn {_id, job} -> read_needs(job) -- placed == [] end) do
      {[], stuck} -> placed ++ Enum.map(stuck, &elem(&1, 0))
      {ready, later} -> place_jobs(later, placed ++ Enum.map(ready, &elem(&1, 0)))
    end
  end

  defp read_needs(%{"needs" => needs}), do: List.wrap(needs)
  defp read_needs(_job), do: []

  defp write_map(fields, path) do
    fields
    |> sort_keys(path)
    |> Enum.flat_map(&write_field(&1, fields[&1], path ++ [&1]))
  end

  defp sort_keys(%{} = fields, ["jobs"]), do: list_jobs(%{"jobs" => fields})

  defp sort_keys(fields, path) do
    known =
      path
      |> list_keys()
      |> Enum.filter(&Map.has_key?(fields, &1))

    other = Enum.sort(Map.keys(fields) -- known)
    known ++ other
  end

  defp list_keys([]), do: @workflow
  defp list_keys(["on", _trigger, "inputs", _name]), do: @input
  defp list_keys(["jobs", _job]), do: @job
  defp list_keys(["jobs", _job, "steps", :item]), do: @step
  defp list_keys(["jobs", _job, "send-back"]), do: @send_back
  defp list_keys(_path), do: []

  defp write_field(key, value, path) when is_map(value) and map_size(value) > 0 do
    value
    |> write_map(path)
    |> indent("  ")
    |> then(&(write_value(key, nil) ++ &1))
  end

  defp write_field(key, [first | _rest] = items, path) when is_map(first) do
    items
    |> Enum.flat_map(&write_item(&1, path ++ [:item]))
    |> indent("  ")
    |> then(&(write_value(key, nil) ++ &1))
  end

  defp write_field(key, value, _path), do: write_value(key, value)

  defp write_item(item, path) when is_map(item) and map_size(item) > 0 do
    [first | rest] = write_map(item, path)
    ["- " <> first | indent(rest, "  ")]
  end

  defp write_item(item, _path) do
    [item]
    |> Ymlr.document!()
    |> split_lines()
  end

  defp write_value(key, value) do
    %{key => value}
    |> Ymlr.document!()
    |> split_lines()
    |> unquote_on()
  end

  defp split_lines(document) do
    document
    |> String.replace_prefix("---\n", "")
    |> String.replace_suffix("\n", "")
    |> String.split("\n")
  end

  defp unquote_on(["'on':" <> rest | lines]), do: ["on:" <> rest | lines]
  defp unquote_on(lines), do: lines

  defp indent(lines, by), do: Enum.map(lines, &indent_line(&1, by))

  defp indent_line("", _by), do: ""
  defp indent_line(line, by), do: by <> line
end
