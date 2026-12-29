defmodule Wardrik.Keys.Request do
  @moduledoc """
  An API key that your code or a model call needs. A `Wardrik.Keys` module gets the key's `name`,
  and the agent's `principal`.

  `Wardrik.Keys` says when it's asked, and [Credentials](credentials.md) compares keys with the
  credentials of a person.

      %Wardrik.Keys.Request{name: "BRAVE_API_KEY", principal: %Wardrik.Principal{id: "agent:support"}}
  """

  @enforce_keys [:name, :principal]
  defstruct [:name, :principal]

  @type t() :: %__MODULE__{name: String.t(), principal: Wardrik.Principal.t() | nil}
end
