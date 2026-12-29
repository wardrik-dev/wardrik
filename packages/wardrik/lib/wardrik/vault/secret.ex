defmodule Wardrik.Vault.Secret do
  @moduledoc """
  A value to seal, and who holds it under what name. See `Wardrik.Vault.put/3`.

  [Credentials](credentials.md) introduces the vault.

      Wardrik.Vault.put(MyApp.Vault, %Wardrik.Vault.Secret{
        principal: %Wardrik.Principal{id: "user:jon"},
        name: "github",
        value: "ghp_..."
      })

  Inspecting it leaves out the value.
  """

  @derive {Inspect, except: [:value]}
  @enforce_keys [:principal, :name, :value]
  defstruct [:principal, :name, :value]

  @type t() :: %__MODULE__{
          principal: Wardrik.Principal.t(),
          name: String.t(),
          value: binary()
        }
end
