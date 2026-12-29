defmodule Wardrik.Credentials do
  @moduledoc """
  Finds the token that a tool needs to act for a user, such as the user's GitHub token.

  Two users can ask the same agent to open an issue, and each issue must come from the right account. So a
  tool doesn't hold a token. It asks for one by name, and gets the token of the user it acts for. If the
  user hasn't signed in to the service, the call waits until they do.

  With `Wardrik`, the `Wardrik.Vault` does this for you. Implement this behaviour when your app already
  keeps its users' tokens. For API keys that belong to your app and not to a user, use `Wardrik.Keys`.

  This module reads the tokens from the app's own table:

      defmodule MyApp.Vault do
        @behaviour Wardrik.Credentials

        @impl true
        def resolve(%{principal: nil}, _opts), do: {:error, "There's no one to act for."}

        def resolve(%{name: name, principal: %{id: id}}, _opts) do
          case MyApp.Tokens.get(id, name) do
            nil -> {:authorize, "https://app.example.com/connect/\#{name}"}
            token -> {:ok, token}
          end
        end
      end

  Give it to an agent as `credentials: {MyApp.Vault, opts}`. A tool fetches what it needs:

      with {:ok, token} <- Wardrik.Credentials.fetch(context, "github") do
        GitHub.create_issue(token, title)
      end

    * `{:authorize, url}` parks the call on a `Wardrik.Credentials.Authorization`.
    * `{:ok, %Wardrik.Credentials.Endpoint{}}` also says where an MCP server is reached, for
      services each person or agent reaches at an address of its own.
    * Call `report_refusal/2` when a service rejects a token, then fetch again.
    * Tokens are never saved or emitted. Keep them out of private data and attributes.

  See the [Credentials](credentials.html) guide.
  """
  alias Wardrik.Context
  alias Wardrik.Credentials.Authorization
  alias Wardrik.Credentials.Request

  @doc """
  Returns the credential the request names: `{:ok, secret}`, `{:authorize, url}` for a sign-in
  first, or `{:error, reason}`.
  """
  @callback resolve(Request.t(), opts :: term()) ::
              {:ok, secret :: term()} | {:authorize, url :: String.t()} | {:error, term()}

  @doc "Called when a service refused the credential the request names. Optional."
  @callback report_refusal(Request.t(), opts :: term()) :: :ok

  @optional_callbacks report_refusal: 2

  @doc """
  Fetches the credential `name` for whoever the turn acts for.

  Returns `{:park, authorization}` if the person must sign in first, and `{:error, reason}` if the
  agent has no credentials module.
  """
  @spec fetch(Context.t(), String.t()) ::
          {:ok, term()} | {:park, Authorization.t()} | {:error, term()}
  def fetch(%Context{credentials: nil}, name), do: {:error, "No credentials to give #{name}."}

  def fetch(%Context{credentials: entry} = context, name) do
    {module, opts} = Context.entry(entry)
    request = build_request(context, name)

    request
    |> module.resolve(opts)
    |> handle_fetch(request)
  end

  @doc "Tells the credentials module that a service refused the credential `name`."
  @spec report_refusal(Context.t(), String.t()) :: :ok
  def report_refusal(%Context{credentials: nil}, _name), do: :ok

  def report_refusal(%Context{credentials: entry} = context, name) do
    {module, opts} = Context.entry(entry)
    request = build_request(context, name)

    if Code.ensure_loaded?(module) and function_exported?(module, :report_refusal, 2),
      do: module.report_refusal(request, opts),
      else: :ok
  end

  defp build_request(context, name) do
    %Request{
      name: name,
      principal: Context.acting_for(context),
      agent: context.agent_id,
      call: find_call_id(context.step)
    }
  end

  defp find_call_id({:tool_call, %Wardrik.ToolCall{id: id}}), do: id
  defp find_call_id(_step), do: nil

  defp handle_fetch({:authorize, url}, %Request{name: name, principal: principal}),
    do: {:park, Authorization.new(name, url, principal)}

  defp handle_fetch(resolved, _request), do: resolved
end
