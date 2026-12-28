defmodule WardrikDaemon.Authenticator do
  @moduledoc """
  Says who sent each HTTP request, from its token. It's the daemon's `Wardrik.HTTP.Authenticator`.

      {Wardrik.HTTP, wardrik: name, authenticator: {WardrikDaemon.Authenticator, store}}

    * The request sends the token as `Authorization: Bearer TOKEN`, or as `Authorization: Basic`.
      Basic credentials carry the token as the password, with any name, or as the name, with no
      password. So a client that reads a URL with the token in it, such as
      `https://wdk_...@agents.example.com` or `https://:wdk_...@agents.example.com`, sends the token
      the way curl and most HTTP libraries send a URL's credentials.
    * The admin's password works in place of a token, such as
      `http://admin:PASSWORD@127.0.0.1:4747`, and acts as `user:admin`. See
      `WardrikDaemon.Password`.
    * A `user:` token, such as `user:acme/@ana`, acts as that user with its groups.
    * An `agent:` token acts as that agent.
    * An `app:` token acts for a person in its org. Each request names the person in the
      `Wardrik-User` header, by their ID in the org: `Wardrik-User: cust_42` with an `app:acme`
      token acts for `acme/@cust_42`. The app is the scope's actor, `{:app, token_id}`.
    * An `app:` token that names no person may open the tool workers' socket,
      `GET /v1/workers`, alone. Its principal is the token's subject, such as `app:acme`, which owns
      nothing, and `WardrikDaemon.Authorizer` lets it serve the agents of the people in its org.
    * An `app:` scope's workers get each person's ID that the app sends in `Wardrik-User`:
      a call that acts for `acme/@cust_42` gets `cust_42`. See `name_principal/2`.
    * A missing, unknown, revoked or expired token is `:unauthorized`. So is an `app:` token
      that names no person on any other route, and any other token that names one.

  See `WardrikDaemon.Tokens`.
  """

  use Wardrik.HTTP.Authenticator

  alias Wardrik.Error
  alias Wardrik.HTTP.Authenticator.Name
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
      scope(store, wardrik, subject, people, conn.path_info)
    else
      :error ->
        {:error,
         Error.new(
           :unauthorized,
           "Send a working token in the Authorization: Bearer header, or in the URL before the @."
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
         {:ok, scope} <- scope(store, wardrik, token, [], []) do
      {:ok, scope}
    else
      _refused -> :error
    end
  end

  @doc """
  Returns the scope of a tool worker at a URL. A token with `subject` gets the same scope when it
  opens the workers' socket. An `app:` worker's actor is `{:app, name}`. See
  `WardrikDaemon.Config.Workers`.
  """
  @spec worker_scope(Wardrik.Store.t(), atom(), String.t(), String.t()) ::
          {:ok, Wardrik.Scope.t()} | {:error, Error.t()}
  def worker_scope(store, wardrik, subject, name),
    do: scope(store, wardrik, %{subject: subject, id: name, groups: []}, [], ["v1", "workers"])

  defp scope(_store, wardrik, %{subject: "user:" <> id, groups: groups}, [], _path),
    do: {:ok, Wardrik.as(wardrik, %Principal{id: id, attributes: %{groups: groups}})}

  defp scope(store, wardrik, %{subject: "agent:" <> id}, [], _path) do
    case Owners.owner(store, id) do
      {:ok, owner} -> {:ok, Wardrik.as(wardrik, owner, actor: {:agent, id})}
      :error -> {:error, Error.new(:unauthorized, "The token's agent is gone.")}
    end
  end

  defp scope(_store, wardrik, %{subject: "app:" <> org} = token, [person], _path) do
    user = Owners.person(org, person)

    if Owners.user?(user),
      do: {:ok, Wardrik.as(wardrik, user, actor: {:app, token.id})},
      else:
        {:error, Error.new(:unauthorized, "Wardrik-User takes a person's ID, such as cust_42.")}
  end

  defp scope(_store, wardrik, %{subject: "app:" <> _org} = token, [], ["v1", "workers"]),
    do: {:ok, Wardrik.as(wardrik, %Principal{id: token.subject}, actor: {:app, token.id})}

  defp scope(_store, _wardrik, %{subject: "app:" <> _org}, _people, _path),
    do:
      {:error,
       Error.new(:unauthorized, "An app token acts for a person. Name them in Wardrik-User.")}

  defp scope(_store, _wardrik, _subject, _people, _path),
    do: {:error, Error.new(:unauthorized, "Only an app token names a person in Wardrik-User.")}

  @doc """
  Names a principal for a tool worker. An app's worker gets a person of the app's org by the ID
  that the app sends in `Wardrik-User`, such as `cust_42` for `acme/@cust_42`. Any other worker gets
  the whole ID.
  """
  @impl Wardrik.HTTP.Authenticator
  def name_principal(%Name{scope: %{actor: {:app, _token}} = scope, principal: principal}, _opts),
    do: String.replace_prefix(principal, read_people(scope.principal.id), "")

  def name_principal(%Name{principal: principal}, _opts), do: principal

  defp read_people("app:" <> org), do: Owners.person(org, "")

  defp read_people(person) do
    person
    |> Owners.org()
    |> Owners.person("")
  end
end
