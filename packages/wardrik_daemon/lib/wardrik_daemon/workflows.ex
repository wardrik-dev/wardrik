defmodule WardrikDaemon.Workflows do
  @moduledoc """
  Reads the deployment's workflows from `workflows/`. The file `workflows/fix-issue.yaml` defines
  the workflow `fix-issue`, which the deployment owns.

      on:
        workflow_dispatch:
          inputs:
            issue: {required: true}
      jobs:
        triage:
          steps:
            - agent: triager
              prompt: Read issue ${{ inputs.issue }}.

  A file can leave out `name`. If the file has a `name`, the name must be the same as the file's
  name. No one can save a workflow for the deployment with the same name as a file, because the
  file defines that workflow. To change the workflow without editing its file, save a copy under a
  new name. See `Wardrik.Workflow`.
  """

  @doc """
  Returns each workflow in `dir` by name, or the reason one doesn't read. A missing directory
  holds none.
  """
  @spec read(Path.t()) :: {:ok, %{String.t() => map()}} | {:error, String.t()}
  def read(dir) do
    dir
    |> Path.join("*.{yaml,yml}")
    |> Path.wildcard()
    |> Enum.reduce_while({:ok, %{}}, &read_file/2)
  end

  defp read_file(path, {:ok, read}) do
    name =
      path
      |> Path.basename()
      |> Path.rootname()

    with {:ok, fields} <- fields(path),
         {:ok, fields} <- name_fields(fields, name),
         {:ok, _workflow} <- Wardrik.Workflow.decode(fields) do
      {:cont, {:ok, Map.put(read, name, fields)}}
    else
      {:error, why} -> {:halt, {:error, "#{path}: #{why}"}}
    end
  end

  defp fields(path) do
    case YamlElixir.read_from_file(path) do
      {:ok, fields} when is_map(fields) ->
        {:ok, fields}

      {:ok, _other} ->
        {:error,
         "isn't a workflow. A workflow is a map with jobs, such as jobs: {build: {steps: [...]}}"}

      {:error, error} ->
        {:error, "isn't YAML: #{Exception.message(error)}"}
    end
  end

  defp name_fields(fields, name) do
    case Map.get(fields, "name", name) do
      ^name ->
        {:ok, Map.put(fields, "name", name)}

      other ->
        {:error,
         "the workflow's name is #{other}, but the file's name is #{name}. Remove name, or " <>
           "make it the same as the file's name."}
    end
  end
end
