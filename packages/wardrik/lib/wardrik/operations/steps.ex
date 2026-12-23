defmodule Wardrik.Operations.Steps do
  @moduledoc false

  alias Wardrik.Catalog
  alias Wardrik.Error
  alias Wardrik.Instance
  alias Wardrik.Operations.Dispatch
  alias Wardrik.Scope
  alias Wardrik.Server.Request

  @doc """
  Checks that the operation `id` exists, among Wardrik's or the host's, and that `input` matches
  its schema. The error's message includes the schema when the operation exists.
  """
  @spec validate(Scope.t(), String.t(), map()) :: :ok | {:error, Error.t()}
  def validate(%Scope{wardrik: wardrik}, id, input) do
    wardrik
    |> Instance.fetch!()
    |> locate(id)
    |> validate_located(id, input)
  end

  defp validate_located(:wardrik, id, input) do
    case Dispatch.validate(id, input) do
      {:ok, _input} -> :ok
      {:error, error} -> {:error, describe_schema(error, Catalog.new().operations[id])}
    end
  end

  defp validate_located({:host, _module, _config, schema}, _id, input) do
    with {:error, error} <- validate_input(input, schema),
         do: {:error, describe_schema(error, {%{input: schema}, nil})}
  end

  defp describe_schema(error, nil), do: error

  defp describe_schema(%Error{message: message} = error, {operation, _root}),
    do: %{
      error
      | message: message <> " The input has this JSON Schema: " <> JSON.encode!(operation.input)
    }

  @doc "Checks that `scope` may run the operation `id` with `input`. Returns the input it would run with."
  @spec check(Scope.t(), String.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def check(%Scope{wardrik: wardrik} = scope, id, input) do
    wardrik
    |> Instance.fetch!()
    |> locate(id)
    |> check_located(scope, id, input)
  end

  defp check_located(:wardrik, scope, id, input), do: Dispatch.check(scope, id, input)

  defp check_located({:host, module, config, schema}, scope, id, input) do
    with :ok <- validate_input(input, schema),
         input = Wardrik.name_owner(scope, input),
         :ok <- module.check(%Request{scope: scope, operation: id, input: input}, config),
         do: {:ok, input}
  end

  @doc "Runs the operation `id` with the input `check/3` returned."
  @spec run(Scope.t(), String.t(), map()) :: {:ok, term()} | {:error, Error.t()}
  def run(%Scope{wardrik: wardrik} = scope, id, input) do
    wardrik
    |> Instance.fetch!()
    |> locate(id)
    |> run_located(scope, id, input)
  end

  defp run_located(:wardrik, scope, id, input), do: Dispatch.run(scope, id, input)

  defp run_located({:host, module, config, _schema}, scope, id, input),
    do: module.run(%Request{scope: scope, operation: id, input: input}, config)

  defp locate(%{host_operations: {module, config}}, id) do
    case module.input(id, config) do
      nil -> :wardrik
      schema -> {:host, module, config, schema}
    end
  end

  defp locate(_wardrik, _id), do: :wardrik

  defp validate_input(input, schema) do
    case JSV.validate(input, JSV.build!(schema)) do
      {:ok, _input} -> :ok
      {:error, error} -> {:error, Error.new(:invalid_request, Exception.message(error))}
    end
  end
end
