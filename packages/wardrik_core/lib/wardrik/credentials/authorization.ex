# reach:disable-for-this-file behaviour_candidate -- park reasons share Wardrik.Format's callbacks
defmodule Wardrik.Credentials.Authorization do
  @moduledoc """
  A sign-in a person must finish before a call can run.

  A call waits on one when `Wardrik.Credentials.fetch/2` has no token yet. Show the person its
  `message`, which names the `url`, then resume the turn once they've signed in.
  """

  @behaviour Wardrik.Format

  alias WardrikCore.Stored.Message

  @enforce_keys [:url, :credential, :message]
  defstruct [:url, :credential, :principal, :message, interrupt: "authorization"]

  @type t() :: %__MODULE__{
          url: String.t(),
          credential: String.t(),
          principal: Wardrik.Principal.t() | nil,
          message: String.t(),
          interrupt: String.t()
        }

  @doc "Returns the sign-in to `credential` at `url`, for `principal`."
  @spec new(String.t(), String.t(), Wardrik.Principal.t() | nil) :: t()
  def new(credential, url, principal \\ nil) do
    %__MODULE__{
      url: url,
      credential: credential,
      principal: principal,
      message: "Sign in to #{credential} at #{url}."
    }
  end

  @impl Wardrik.Format
  def type, do: "authorization"

  @impl Wardrik.Format
  def version, do: 1

  @impl Wardrik.Format
  def dump(%__MODULE__{} = authorization) do
    %{
      "url" => authorization.url,
      "credential" => authorization.credential,
      "principal" => authorization.principal && Message.principal(authorization.principal)
    }
  end

  @impl Wardrik.Format
  def load(1, %{"url" => url, "credential" => credential, "principal" => principal}) do
    principal = principal && Message.read_principal(principal)
    {:ok, new(credential, url, principal)}
  end
end
