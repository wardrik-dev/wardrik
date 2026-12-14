defmodule WardrikDaemon.Authenticator do
  @moduledoc """
  Says who sent each HTTP request, from its `Authorization: Bearer` token. It's the daemon's
  `Wardrik.HTTP.Authenticator`.

      {Wardrik.HTTP, wardrik: name, authenticator: {WardrikDaemon.Authenticator, store}}

    * A `user:` token acts as that user, as `user:acme/@ana`, with its groups.
    * An `agent:` token acts as that agent, as its own tools do.
    * An `app:` token acts for a person in its org. Each request names the person in the
      `Wardrik-User` header, by their ID in the org: `Wardrik-User: cust_42` with an `app:acme`
      token acts for `acme/@cust_42`. The app is the scope's actor, as `{:app, token_id}`.
    * A missing, unknown, revoked or expired token is `:unauthorized`. So is an `app:` token
      that names no person, and any other token that names one.

  See `WardrikDaemon.Tokens`.
  """

  @behaviour Wardrik.HTTP.Authenticator

  alias Wardrik.Error
  alias Wardrik.HTTP.Authenticator.Request
  alias Wardrik.Principal
  alias WardrikDaemon.Owners
  alias WardrikDaemon.Tokens
  alias WardrikDaemon.Tokens.Token

  @impl Wardrik.HTTP.Authenticator
  @spec authenticate(Request.t(), Wardrik.Store.t()) ::
          {:ok, Wardrik.Scope.t()} | {:error, Error.t()}
  def authenticate(%Request{conn: conn, wardrik: wardrik}, store) do
    people = Plug.Conn.get_req_header(conn, "wardrik-user")

    with ["Bearer " <> secret] <- Plug.Conn.get_req_header(conn, "authorization"),
         {:ok, token} <- Tokens.verify(store, secret) do
      scope(store, wardrik, token, people)
    else
      _refused ->
        {:error, Error.new(:unauthorized, "Send a token that works, as Authorization: Bearer.")}
    end
  end

  @doc "Returns the scope for a token `secret`. The dashboard stores this secret in its session."
  @spec for_secret(Wardrik.Store.t(), atom(), String.t()) :: {:ok, Wardrik.Scope.t()} | :error
  def for_secret(store, wardrik, secret) do
    with {:ok, token} <- Tokens.verify(store, secret),
         {:ok, scope} <- scope(store, wardrik, token, []) do
      {:ok, scope}
    else
      _refused -> :error
    end
  end

  defp scope(_store, wardrik, %Token{subject: "user:" <> id, groups: groups}, []),
    do: {:ok, Wardrik.as(wardrik, %Principal{id: id, attributes: %{groups: groups}})}

  defp scope(store, wardrik, %Token{subject: "agent:" <> id}, []) do
    case Owners.owner(store, id) do
      {:ok, owner} -> {:ok, Wardrik.as(wardrik, owner, actor: {:agent, id})}
      :error -> {:error, Error.new(:unauthorized, "The token's agent is gone.")}
    end
  end

  defp scope(_store, wardrik, %Token{subject: "app:" <> org} = token, [person]) do
    user = Owners.person(org, person)

    if Owners.user?(user),
      do: {:ok, Wardrik.as(wardrik, user, actor: {:app, token.id})},
      else: {:error, Error.new(:unauthorized, "Wardrik-User takes a person's ID, as cust_42.")}
  end

  defp scope(_store, _wardrik, %Token{subject: "app:" <> _org}, _people),
    do:
      {:error,
       Error.new(:unauthorized, "An app token acts for a person. Name them in Wardrik-User.")}

  defp scope(_store, _wardrik, %Token{}, _people),
    do: {:error, Error.new(:unauthorized, "Only an app token names a person in Wardrik-User.")}
end
