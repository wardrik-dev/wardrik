defmodule Wardrik.HostOperations do
  @moduledoc """
  Operations that your app runs beside Wardrik's, which a suggestion's steps can name. An agent
  can then suggest, for example, an agent that only your app knows how to make. Give the module to
  Wardrik's `:host_operations` option in a `{module, config}` tuple.

  An operation is a named action, such as `agent.define`: see [Operations](operations.md). A
  suggestion is a list of operations that an agent proposes and a person accepts: see
  `Wardrik.Suggestions`.

      host_operations: {MyApp.SuggestedOperations, %{repo: MyApp.Repo}}

  Wardrik checks a step's input against the JSON Schema that `input/2` returns, and puts the
  suggestion's owner in place of the owner `me`. Before any step of a suggestion runs, Wardrik calls
  `check/2` for every step, so a step that `check/2` allows must be one the person may run.
  """

  alias Wardrik.Error
  alias Wardrik.Server.Request

  @typedoc "Your config from the option."
  @type config() :: term()

  @doc "Returns the JSON Schema of the operation `id`'s input, or `nil` when your app has no such operation."
  @callback input(id :: String.t(), config()) :: map() | nil

  @doc "Checks that the request's scope may run its operation with its input, without running it."
  @callback check(Request.t(), config()) :: :ok | {:error, Error.t()}

  @doc "Runs the request's operation with its input, in its scope."
  @callback run(Request.t(), config()) :: {:ok, term()} | {:error, Error.t()}
end
