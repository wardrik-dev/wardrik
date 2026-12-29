defmodule Wardrik.Error do
  @moduledoc """
  Says why an operation failed. Every operation returns `{:error, %Wardrik.Error{}}` when it
  fails. You handle it in a `case` or a `with`, in the same way that you handle the changeset that
  a failed `Ecto.Repo.insert/2` returns.

  Operations are functions such as `Wardrik.Agent.ask/4`: see
  [Operations](https://hexdocs.pm/wardrik/operations.html). Match on `type` to decide what your
  app does, and show `message` to the user:

      %Wardrik.Error{type: :not_found, message: "No agent agt_1."}

  `type` is one of `t:type/0`. `message` is a sentence that a person can read.
  """

  defexception [:type, :message]

  @type type() ::
          :invalid_request
          | :unauthorized
          | :forbidden
          | :not_found
          | :conflict
          | :not_supported
          | :unavailable
          | :internal

  @type t() :: %__MODULE__{type: type(), message: String.t()}

  @doc "Returns an error of `type` with `message`."
  @spec new(type(), String.t()) :: t()
  def new(type, message), do: %__MODULE__{type: type, message: message}

  @doc """
  Returns `error` as the protocol's JSON error body.

      Wardrik.Error.json(Wardrik.Error.new(:not_found, "No agent agt_1."))
      #=> %{"error" => %{"type" => "not_found", "message" => "No agent agt_1."}}
  """
  @spec json(t()) :: map()
  def json(%__MODULE__{type: type, message: message}),
    do: %{"error" => %{"type" => Atom.to_string(type), "message" => message}}
end
