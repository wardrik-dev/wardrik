defmodule WardrikDaemon.Authenticator do
  @moduledoc """
  Says who sent each HTTP request, from its token. It's the daemon's `Wardrik.HTTP.Authenticator`.

      {Wardrik.HTTP, wardrik: name, authenticator: {WardrikDaemon.Authenticator, store}}

    * The request sends the token as `Authorization: Bearer TOKEN`, or as `Authorization: Basic`.
      Basic credentials carry the token as the password, with any name, or as the name, with no
      password. So a client that reads a URL with the token in it, as
      `https://wdk_...@agents.example.com` or `https://:wdk_...@agents.example.com`, sends the token
      the way curl and most HTTP libraries send a URL's credentials.
    * The admin's password works in place of a token, as `http://admin:PASSWORD@127.0.0.1:4747`,
      and acts as `user:admin`. See `WardrikDaemon.Password`.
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
  alias WardrikDaemon.Config.Access
  alias WardrikDaemon.Owners
  alias WardrikDaemon.Password
  alias WardrikDaemon.Tokens

  @password %{subject: "user:" <> Access.admin(), groups: []}

  @impl Wardrik.HTTP.Authenticator
  @spec authenticate(Request.t(), Wardrik.Store.t()) ::
          {:ok, Wardrik.Scope.t()} | {:error, Error.t()}
  def authenticate(%Request{conn: conn, wardrik: wardrik}, store) do
    people = Plug.Conn.get_req_header(conn, "wardrik-user")

    with {:ok, secret} <- read_secret(conn),
         {:ok, subject} <- find_subject(store, secret) do
      scope(store, wardrik, subject, people)
    else
      :error ->
        {:error,
         Error.new(
           :unauthorized,
           "Send a token that works, as Authorization: Bearer, or in the URL before the @."
         )}
    end
  end

  defp find_subject(store, secret) do
    with :error <- Tokens.verify(store, secret),
         do: if(Password.valid?(store, secret), do: {:ok, @password}, else: :error)
  end

  defp read_secret(conn) do
    case Plug.Conn.get_req_header(conn, "authorization") do
      [header] -> read_header(header)
      _none_or_several -> :error
    end
  end

  defp read_header(header) do
    case String.split(header, " ", parts: 2) do
      [scheme, credentials] ->
        scheme
        |> String.downcase()
        |> read_credentials(String.trim(credentials))

      _bare ->
        :error
    end
  end

  defp read_credentials("bearer", ""), do: :error
  defp read_credentials("bearer", secret), do: {:ok, secret}

  defp read_credentials("basic", encoded) do
    with {:ok, pair} <- Base.decode64(encoded),
         [name, password] <- String.split(pair, ":", parts: 2) do
      pick_secret(name, password)
    else
      _malformed -> :error
    end
  end

  defp read_credentials(_scheme, _credentials), do: :error

  defp pick_secret("", ""), do: :error
  defp pick_secret(name, ""), do: {:ok, name}
  defp pick_secret(_name, password), do: {:ok, password}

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

  defp scope(_store, wardrik, %{subject: "user:" <> id, groups: groups}, []),
    do: {:ok, Wardrik.as(wardrik, %Principal{id: id, attributes: %{groups: groups}})}

  defp scope(store, wardrik, %{subject: "agent:" <> id}, []) do
    case Owners.owner(store, id) do
      {:ok, owner} -> {:ok, Wardrik.as(wardrik, owner, actor: {:agent, id})}
      :error -> {:error, Error.new(:unauthorized, "The token's agent is gone.")}
    end
  end

  defp scope(_store, wardrik, %{subject: "app:" <> org} = token, [person]) do
    user = Owners.person(org, person)

    if Owners.user?(user),
      do: {:ok, Wardrik.as(wardrik, user, actor: {:app, token.id})},
      else: {:error, Error.new(:unauthorized, "Wardrik-User takes a person's ID, as cust_42.")}
  end

  defp scope(_store, _wardrik, %{subject: "app:" <> _org}, _people),
    do:
      {:error,
       Error.new(:unauthorized, "An app token acts for a person. Name them in Wardrik-User.")}

  defp scope(_store, _wardrik, _subject, _people),
    do: {:error, Error.new(:unauthorized, "Only an app token names a person in Wardrik-User.")}
end
