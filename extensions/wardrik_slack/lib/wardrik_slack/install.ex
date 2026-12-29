defmodule WardrikSlack.Install do
  @moduledoc """
  Lets your customers add your Slack app to their own workspaces, with an "Add to Slack" button in
  your app.

  You need this only if several workspaces use one app. For one workspace, give `WardrikSlack` its
  `:token` instead. For many, leave the token out and give the app's client ID and secret. Wardrik
  then gets a token for each workspace when someone adds the app:

      slack:
        {WardrikSlack,
         client_id: "...",
         client_secret: "...",
         redirect_uri: "https://app.example.com/slack/installed",
         signing_secret: "...",
         installations: :stored,
         identities: {MyApp.ChatMembers, []}}

  Set the app's **Redirect URL**, under **OAuth & Permissions**, to `:redirect_uri`. Tokens are
  sealed with Wardrik's `:vault_keys`.

      # 1. Send someone to Slack
      {:ok, url} =
        Wardrik.Channels.install_url(MyApp.AgentRuntime,
          channel: "slack",
          owner: "acme",
          return_to: "/settings"
        )

      # 2. In your :redirect_uri route
      installed =
        Wardrik.Channels.complete_install(MyApp.AgentRuntime,
          channel: "slack",
          owner: "acme",
          query: conn.query_params
        )

      case installed do
        {:ok, _installation, return_to} -> redirect(conn, external: return_to || "/")
        {:error, message} -> send_resp(conn, 400, message)
      end

  The URL lasts ten minutes, and only adds a workspace for the owner it was made for.
  """

  alias Wardrik.Channel.Installation
  alias Wardrik.Chat.Channel
  alias Wardrik.Reason
  alias WardrikSlack.API

  @authorize "https://slack.com/oauth/v2/authorize"
  @scopes ~w(assistant:write channels:history channels:read chat:write chat:write.public groups:history
             groups:read reactions:write users:read users:read.email)
  @expires 600

  @doc "Returns the bot scopes the app asks for."
  @spec scopes() :: [String.t()]
  def scopes, do: @scopes

  @doc """
  Returns the Slack URL where someone adds the app for `owner`.

  ## Options

    * `:return_to` - where to send them once it's added. Returned by `complete_install/3`.
  """
  @spec url(Channel.t(), String.t(), keyword()) :: {:ok, String.t()} | {:error, String.t()}
  def url(channel, owner, opts \\ []) do
    with {:ok, id, secret} <- client(channel) do
      state =
        sign(
          %{"o" => owner, "r" => opts[:return_to], "e" => System.os_time(:second) + @expires},
          secret
        )

      query =
        [
          client_id: id,
          scope: Enum.join(@scopes, ","),
          state: state,
          redirect_uri: channel.options[:redirect_uri]
        ]
        |> Enum.reject(fn {_key, value} -> is_nil(value) end)
        |> URI.encode_query()

      {:ok, @authorize <> "?" <> query}
    end
  end

  @doc """
  Adds the app to a workspace for `owner`, from the `query` Slack redirects back with.

  Returns the installation and the `:return_to` given to `url/3`, or `{:error, message}`.
  """
  @spec complete_install(Channel.t(), String.t(), map()) ::
          {:ok, Installation.t(), String.t() | nil} | {:error, String.t()}
  def complete_install(channel, owner, query) do
    with {:ok, id, secret} <- client(channel),
         {:ok, state} <- verify(query["state"], secret, owner),
         {:ok, code} <- code(query),
         {:ok, installation} <- exchange(channel, code, {id, secret}, owner),
         :ok <- Channel.install(channel, installation) do
      {:ok, installation, state["r"]}
    end
  end

  defp client(%Channel{name: name, options: options}) do
    case {options[:client_id], options[:client_secret]} do
      {id, secret} when is_binary(id) and is_binary(secret) ->
        {:ok, id, secret}

      _unnamed ->
        {:error,
         "#{name} is added with its token alone. Give it client_id and client_secret to add it to more workspaces."}
    end
  end

  defp code(%{"code" => code}) when is_binary(code), do: {:ok, code}

  defp code(%{"error" => error}),
    do: {:error, "Slack didn't add the app: #{error}. Start again to add it."}

  defp code(_query), do: {:error, "Slack sent no code back. Start again to add the app."}

  defp exchange(channel, code, {id, secret}, owner) do
    form =
      Enum.reject(
        [
          client_id: id,
          client_secret: secret,
          code: code,
          redirect_uri: channel.options[:redirect_uri]
        ],
        fn {_key, value} -> is_nil(value) end
      )

    case API.call("oauth.v2.access", [form: form] ++ API.req_options(channel)) do
      {:ok, %{"access_token" => token, "team" => %{"id" => team} = workspace}} ->
        {:ok,
         %Installation{
           channel: channel.name,
           workspace: team,
           name: workspace["name"],
           owner: owner,
           token: token
         }}

      {:error, reason} ->
        {:error,
         "Slack didn't give the app its token (#{Reason.message(reason)}). Start again to add it."}
    end
  end

  defp sign(state, secret) do
    payload =
      state
      |> JSON.encode!()
      |> Base.url_encode64(padding: false)

    payload <> "." <> mac(payload, secret)
  end

  defp verify(text, secret, owner) when is_binary(text) do
    with [payload, mac] <- String.split(text, ".", parts: 2),
         true <- same?(mac, mac(payload, secret)),
         {:ok, json} <- Base.url_decode64(payload, padding: false),
         {:ok, %{"o" => ^owner, "e" => expires} = state} <- JSON.decode(json),
         true <- System.os_time(:second) <= expires do
      {:ok, state}
    else
      _unverified -> refuse()
    end
  end

  defp verify(_none, _secret, _owner), do: refuse()

  defp refuse,
    do:
      {:error,
       "This was started by someone else, for another org, or too long ago. Start again to add the app."}

  defp same?(given, expected),
    do: byte_size(given) == byte_size(expected) and :crypto.hash_equals(given, expected)

  defp mac(payload, secret) do
    mac = :crypto.mac(:hmac, :sha256, secret, payload)
    Base.url_encode64(mac, padding: false)
  end
end
