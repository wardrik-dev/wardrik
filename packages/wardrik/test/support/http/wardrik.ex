defmodule Wardrik.Test.HTTP do
  @moduledoc "Starts a Wardrik for a test, signs Maria in to it, and answers with a test model."

  import ExUnit.Callbacks, only: [start_supervised!: 1]
  import Plug.Conn
  import Plug.Test

  def start_wardrik(context) do
    store = Wardrik.Store.ETS.new(name: :"store #{context.test}")
    name = :"wardrik #{context.test}"

    start_supervised!({Wardrik.Store, store})
    {fake, endpoints} = Wardrik.Test.Model.start()

    start_supervised!(
      {Wardrik,
       Wardrik.new(
         [
           name: name,
           authorizer: {Wardrik.Test.Allow, []},
           resolver: {Wardrik.Test.Owned, name},
           store: store,
           deployment: "test",
           vault_keys: [Wardrik.Vault.generate_key()],
           channels: Map.get(context, :channels, []),
           endpoints: endpoints
         ] ++ Keyword.take(Map.to_list(context), [:oauth])
       )}
    )

    secret = Wardrik.Test.HTTP.Authenticator.start(name, "acme/@maria")
    %{wardrik: name, owner: Wardrik.as(name, "acme/@maria"), secret: secret, fake: fake}
  end

  @doc "Returns `Wardrik.HTTP`'s options for the test's Wardrik, with `opts`."
  def http(context, opts \\ []),
    do:
      [wardrik: context.wardrik, authenticator: {Wardrik.Test.HTTP.Authenticator, []}] ++
        Map.get(context, :http, []) ++ opts

  def answers(context, responses), do: Wardrik.Testing.Model.answer(context.fake, responses)

  def answer(text),
    do: %ReqLLM.Response{
      id: "resp",
      model: "test",
      context: nil,
      message: ReqLLM.Context.assistant(text)
    }

  def request(context, method, path, body \\ nil, headers \\ []) do
    opts =
      context
      |> http()
      |> Wardrik.HTTP.init()

    method
    |> conn(path, encode(body))
    |> put_req_header("authorization", "Bearer " <> context.secret)
    |> put_req_header("content-type", "application/json")
    |> merge_req_headers(headers)
    |> Wardrik.HTTP.call(opts)
  end

  def body(conn), do: JSON.decode!(conn.resp_body)

  @doc "Returns `id` as one path segment, with everything but unreserved characters encoded."
  def segment(id), do: URI.encode(id, &URI.char_unreserved?/1)

  defp encode(nil), do: ""
  defp encode(body) when is_binary(body), do: body
  defp encode(body), do: JSON.encode!(body)
end

defmodule Wardrik.Test.HTTP.Authenticator do
  @moduledoc "Takes the secrets that a test sends in `Authorization: Bearer` to sign principals in, until one is revoked."

  use Wardrik.HTTP.Authenticator

  import Plug.Conn, only: [get_req_header: 2]

  @doc "Signs `principal` in to the test's Wardrik `name`. Returns the secret it sends."
  def start(name, principal) do
    signed_in = handle_sign_in(name)

    ExUnit.Callbacks.start_supervised!(%{
      id: signed_in,
      start: {Agent, :start_link, [fn -> %{} end, [name: signed_in]]}
    })

    sign_in(name, principal)
  end

  @doc "Signs `principal` in too. Returns the secret it sends."
  def sign_in(name, principal) do
    unique = System.unique_integer([:positive])
    secret = "secret-" <> Integer.to_string(unique)

    name
    |> handle_sign_in()
    |> Agent.update(&Map.put(&1, secret, principal))

    secret
  end

  @doc "Signs out whoever sends `secret`."
  def revoke(name, secret) do
    name
    |> handle_sign_in()
    |> Agent.update(&Map.delete(&1, secret))
  end

  @impl Wardrik.HTTP.Authenticator
  def authenticate(%{conn: conn, wardrik: wardrik}, _opts) do
    signed_in = handle_sign_in(wardrik)

    with ["Bearer " <> secret] <- get_req_header(conn, "authorization"),
         principal when is_binary(principal) <- Agent.get(signed_in, &Map.get(&1, secret)) do
      {:ok, Wardrik.as(wardrik, principal)}
    else
      _unknown -> {:error, Wardrik.Error.new(:unauthorized, "Sign in first.")}
    end
  end

  @doc "Names a principal for a worker as the principal and the worker's own principal, joined."
  @impl Wardrik.HTTP.Authenticator
  def name_principal(%Wardrik.HTTP.Authenticator.Name{scope: scope, principal: principal}, _opts),
    do: principal <> " for " <> scope.principal.id

  defp handle_sign_in(name), do: Module.concat(name, SignedIn)
end

defmodule Wardrik.Test.HTTP.Bare do
  @moduledoc "An authenticator that declares the behaviour without `use`, and signs in as the test authenticator does."
  @behaviour Wardrik.HTTP.Authenticator

  @impl Wardrik.HTTP.Authenticator
  def authenticate(request, opts), do: Wardrik.Test.HTTP.Authenticator.authenticate(request, opts)
end

defmodule Wardrik.Test.HTTP.Channel do
  @moduledoc "A channel that answers each request with where it was sent, its body, and its signature."
  @behaviour Wardrik.Channel

  @impl Wardrik.Channel
  def child_spec(_opts), do: %{id: __MODULE__, start: {Agent, :start_link, [fn -> nil end]}}

  @impl Wardrik.Channel
  def request(%{path: path, body: body, headers: headers}, _opts) do
    %{
      status: 200,
      headers: %{"content-type" => "text/plain"},
      body: "#{path} #{body} #{headers["x-slack-signature"]}"
    }
  end
end
