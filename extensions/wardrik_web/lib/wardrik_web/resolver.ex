defmodule WardrikWeb.Resolver do
  @moduledoc """
  Decides who can open the dashboard, and which user of your app they are.

  It does the job of the plug that loads `current_user` and sends everyone else to the sign-in
  page. The dashboard gives your module the session and the assigns that your `:on_mount` hooks
  set. Your module returns the `Wardrik.Scope` of the signed-in user, or an error to refuse them:

      defmodule MyAppWeb.WardrikResolver do
        @behaviour WardrikWeb.Resolver

        @impl true
        def scope(%WardrikWeb.Resolver.Request{session: %{"user_id" => id}}, _opts),
          do: {:ok, Wardrik.as(MyApp.AgentRuntime, id)}

        def scope(_request, _opts),
          do: {:error, Wardrik.Error.new(:unauthorized, "Sign in first.")}
      end

  The resolver decides only who the person is. Your `Wardrik.Authorizer` checks each action that
  they take on the dashboard: see [Who may do what](https://hexdocs.pm/wardrik/access.html).

  The dashboard calls the resolver each time a page loads. When you remove someone's access, they
  lose the dashboard the next time their browser reconnects.
  """

  defmodule Request do
    @moduledoc """
    The request a resolver receives.

      * `:session` - the Plug session, with string keys.
      * `:endpoint` - the Phoenix endpoint serving the dashboard.
      * `:assigns` - the LiveView's assigns after your `:on_mount` hooks ran. For example,
        `:current_user`.
    """

    @enforce_keys [:session, :endpoint, :assigns]
    defstruct [:session, :endpoint, :assigns]

    @type t() :: %__MODULE__{session: map(), endpoint: module(), assigns: map()}
  end

  @doc "Returns the scope for the signed-in person, or an error that refuses access."
  @callback scope(Request.t(), opts :: term()) ::
              {:ok, Wardrik.Scope.t()} | {:error, Wardrik.Error.t()}

  @doc """
  Returns names by ID for `ids`, that pages show in place of the IDs. An ID left out shows as itself.
  Optional: without it, pages show IDs.

  The IDs are of agents that the person's scope lists. On the Audit page, they're also of the people
  and agents that made the changes.
  """
  @callback names(Request.t(), ids :: [String.t()], opts :: term()) :: %{
              String.t() => String.t()
            }

  @doc """
  Returns the names and IDs of the models that the person can choose for an agent. A form then shows
  each model field as a list that people search by name. Optional: without it, or when it returns
  none, people type the model's ID.

      def models(_request, _opts),
        do: [{"Anthropic: Claude Haiku 4.5", "anthropic:claude-haiku-4-5"}]

  People can still type an ID that isn't in the list. The dashboard calls this when a page with a
  model field opens.
  """
  @callback models(Request.t(), opts :: term()) :: [{name :: String.t(), id :: String.t()}]

  @doc """
  Returns the deployment's IANA time zone, such as `"America/Los_Angeles"`. Pages show times in it,
  and name the zone beside each time for a person whose browser is in another zone. Optional:
  without it, pages show times in `"Etc/UTC"`.

      def timezone(_request, _opts), do: "America/Los_Angeles"
  """
  @callback timezone(Request.t(), opts :: term()) :: String.t()

  @optional_callbacks names: 3, models: 2, timezone: 2
end
