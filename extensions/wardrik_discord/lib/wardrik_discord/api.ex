defmodule WardrikDiscord.API do
  @moduledoc """
  Calls Discord's HTTP API, version 10, acting as the bot.

    * Merges in the channel's `:req_options`.
    * Retries rate-limited, 5xx and dropped requests up to five times. A rate-limited request waits
      for the time in Discord's `Retry-After` header.
    * Every message it posts or edits mentions nobody, so text from an agent can't ping
      `@everyone` or a person. Mentions such as `<@123>` still show as names.
  """

  @api "https://discord.com/api/v10"
  @retried [retry: :transient, max_retries: 5]
  @quiet %{parse: []}

  @typedoc "Discord's error: its JSON error code and message, or the HTTP status when it sent neither."
  @type error() :: {:discord, integer(), String.t()} | {:status, integer()} | Exception.t()

  @doc """
  Sends `method` to `path` with the bot's `:token`. Returns Discord's reply, or `nil` when it sent
  none.

      WardrikDiscord.API.request(:get, "/users/@me", token: token)

  `:body` is sent as JSON. `:req_options` are merged into the request. `[]` unless set.
  `:api_url` is where Discord's API is served, `#{@api}` unless set.
  """
  @spec request(atom(), String.t(), keyword()) :: {:ok, term()} | {:error, error()}
  def request(method, path, args) do
    options =
      [
        method: method,
        url: Keyword.get(args, :api_url, @api) <> path,
        headers: [{"authorization", "Bot " <> Keyword.fetch!(args, :token)}]
      ] ++ build_body(args) ++ @retried ++ Keyword.get(args, :req_options, [])

    options
    |> Req.request()
    |> read_reply()
  end

  defp build_body(args) do
    case Keyword.fetch(args, :body) do
      {:ok, body} -> [json: body]
      :error -> []
    end
  end

  defp read_reply({:ok, %Req.Response{status: 204}}), do: {:ok, nil}

  defp read_reply({:ok, %Req.Response{status: status, body: body}}) when status in 200..299,
    do: {:ok, body}

  defp read_reply({:ok, %Req.Response{body: %{"code" => code, "message" => message}}}),
    do: {:error, {:discord, code, message}}

  defp read_reply({:ok, %Req.Response{status: status}}), do: {:error, {:status, status}}
  defp read_reply({:error, reason}), do: {:error, reason}

  @doc "Like `request/3`, with the bot token, `:api_url` and `:req_options` of `workspace`."
  @spec request_in(Wardrik.Chat.Workspace.t(), atom(), String.t(), keyword()) ::
          {:ok, term()} | {:error, error()}
  def request_in(
        %Wardrik.Chat.Workspace{channel: channel, installation: installation},
        method,
        path,
        args \\ []
      ) do
    %Wardrik.Chat.Channel{options: options} = channel
    api_url = Keyword.get(options, :api_url, @api)

    request(
      method,
      path,
      [token: installation.token, api_url: api_url, req_options: req_options(channel)] ++ args
    )
  end

  @doc """
  Posts `message` in the Discord channel or thread `place`. It mentions nobody unless `message`
  has its own `:allowed_mentions`, so an agent's text can't ping a channel.
  """
  @spec post_message(Wardrik.Chat.Workspace.t(), String.t(), map()) ::
          {:ok, map()} | {:error, error()}
  def post_message(workspace, place, message) do
    body = Map.put_new(message, :allowed_mentions, @quiet)
    request_in(workspace, :post, "/channels/#{place}/messages", body: body)
  end

  @doc "Replaces message `id` in `place` with `message`, mentioning nobody."
  @spec edit_message(Wardrik.Chat.Workspace.t(), String.t(), String.t(), map()) ::
          {:ok, map()} | {:error, error()}
  def edit_message(workspace, place, id, message) do
    body = Map.put(message, :allowed_mentions, @quiet)
    request_in(workspace, :patch, "/channels/#{place}/messages/#{id}", body: body)
  end

  @doc """
  Adds the bot's `emoji` reaction to message `id` in `place`, or removes it with `:delete`. Always
  returns `:ok`: a reaction only shows where things stand.
  """
  @spec react(Wardrik.Chat.Workspace.t(), :put | :delete,
          place: String.t(),
          id: String.t(),
          emoji: String.t()
        ) ::
          :ok
  def react(workspace, method, opts) do
    emoji =
      opts
      |> Keyword.fetch!(:emoji)
      |> URI.encode()

    path = "/channels/#{opts[:place]}/messages/#{opts[:id]}/reactions/#{emoji}/@me"
    _reacted = request_in(workspace, method, path)
    :ok
  end

  @doc "Returns the channel's `:req_options`. `[]` unless set."
  @spec req_options(Wardrik.Chat.Channel.t()) :: keyword()
  def req_options(%Wardrik.Chat.Channel{options: options}),
    do: Keyword.get(options, :req_options, [])

  @doc """
  Returns Discord's error in words.

      WardrikDiscord.API.describe_error({:discord, 50013, "Missing Permissions"})
      #=> "Missing Permissions (50013)"
  """
  @spec describe_error(error()) :: String.t()
  def describe_error({:discord, code, message}), do: "#{message} (#{code})"
  def describe_error({:status, status}), do: "HTTP status #{status}"
  def describe_error(%{__exception__: true} = error), do: Exception.message(error)
end
