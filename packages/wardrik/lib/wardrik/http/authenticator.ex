defmodule Wardrik.HTTP.Authenticator do
  @moduledoc """
  Signs in the caller of each HTTP request, and returns the `Wardrik.Scope` that the request runs in.
  `Wardrik.HTTP` requires one.

  It does what your app's sign-in plug does: it reads a session or a token, and finds the user who is
  asking. `Wardrik.Authorizer` then decides what that user may do. [HTTP](http.md) sets one up.

      defmodule MyAppWeb.WardrikSession do
        use Wardrik.HTTP.Authenticator

        @impl true
        def authenticate(%{conn: conn, server: server, wardrik: wardrik}, _opts) do
          with ["Bearer " <> token] <- Plug.Conn.get_req_header(conn, "authorization"),
               {:ok, id} <- Phoenix.Token.verify(MyAppWeb.Endpoint, "wardrik", token, max_age: 86_400) do
            {:ok, Wardrik.Scope.new(server, wardrik: wardrik, principal: id)}
          else
            _not_signed_in -> {:error, Wardrik.Error.new(:unauthorized, "Sign in first.")}
          end
        end
      end

  It runs again now and then while an event stream or worker socket is open. An error closes it.

  `use Wardrik.HTTP.Authenticator` declares the behaviour and names each principal by its ID.
  `c:name_principal/2` describes how. Define `name_principal/2` to name principals another way.

  An authenticator that declares the behaviour with `@behaviour` and doesn't define
  `name_principal/2` still works: its workers get each principal's ID, and the endpoint logs a
  deprecation warning when it starts. A later 0.x release removes that fallback and makes
  `name_principal/2` required. Write `use Wardrik.HTTP.Authenticator` to keep the ID.
  """

  alias Wardrik.HTTP.Authenticator.Name

  require Logger

  defmacro __using__(_opts) do
    quote do
      @behaviour Wardrik.HTTP.Authenticator

      @impl Wardrik.HTTP.Authenticator
      def name_principal(%Wardrik.HTTP.Authenticator.Name{principal: principal}, _opts),
        do: principal

      defoverridable name_principal: 2
    end
  end

  @doc "Returns the scope the request's `conn` acts in, or an error."
  @callback authenticate(Wardrik.HTTP.Authenticator.Request.t(), opts :: term()) ::
              {:ok, Wardrik.Scope.t()} | {:error, Wardrik.Error.t()}

  @doc """
  Returns what a tool worker in the name's `scope` sees for the principal ID `principal` in the
  `principal` of each call's `_meta`. A worker is told only of the calls of agents that your
  authorizer lets its scope `agent.serve`, so name the principal by the ID that the worker's own
  app uses. `use Wardrik.HTTP.Authenticator` returns the ID unchanged.
  """
  @callback name_principal(Name.t(), opts :: term()) :: String.t()

  @optional_callbacks name_principal: 2

  @doc false
  @spec build_name({module(), term()}) :: (Name.t() -> String.t())
  def build_name({module, opts}) do
    Code.ensure_loaded!(module)

    if function_exported?(module, :name_principal, 2),
      do: &module.name_principal(&1, opts),
      else: warn_deprecated(module)
  end

  defp warn_deprecated(module) do
    Logger.warning(
      "#{inspect(module)} doesn't define name_principal/2, so tool workers get each principal's " <>
        "ID. Write `use Wardrik.HTTP.Authenticator` in it, or define name_principal/2. A later " <>
        "release requires it."
    )

    fn %Name{principal: principal} -> principal end
  end
end
