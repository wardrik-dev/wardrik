defmodule WardrikTelegram.API do
  @moduledoc """
  Calls Telegram's Bot API, acting as the bot.

    * Merges in the channel's `:req_options`.
    * Retries rate-limited, 5xx and dropped requests up to five times. A rate-limited request waits
      for the time that Telegram's answer gives.
    * Telegram takes the bot's token in the URL, so nothing here logs a URL.
  """

  alias Wardrik.Chat.Channel
  alias Wardrik.Chat.Workspace

  @api "https://api.telegram.org"
  @retries 5
  @longest_wait 60

  @typedoc "Telegram's error: its code and description, or the HTTP status when it sent neither."
  @type error() :: {:telegram, integer(), String.t()} | {:status, integer()} | Exception.t()

  @doc """
  Calls `method` with the bot's `:token`, and returns its result.

      WardrikTelegram.API.request("getMe", token: token)
      #=> {:ok, %{"id" => 123, "username" => "helper_bot"}}

  `:params` is sent as JSON. `:req_options` are merged into the request. `[]` unless set.
  `:api_url` is where Telegram's API is served, `#{@api}` unless set.
  """
  @spec request(String.t(), keyword()) :: {:ok, term()} | {:error, error()}
  def request(method, args) do
    url = Keyword.get(args, :api_url, @api)
    token = Keyword.fetch!(args, :token)

    options =
      [
        method: :post,
        url: "#{url}/bot#{token}/#{method}",
        json: Keyword.get(args, :params, %{}),
        retry: &choose_retry/2,
        max_retries: @retries
      ] ++ Keyword.get(args, :req_options, [])

    options
    |> Req.request()
    |> read_reply()
  end

  defp choose_retry(_request, %Req.Response{
         status: 429,
         body: %{"parameters" => %{"retry_after" => seconds}}
       }),
       do: {:delay, min(seconds, @longest_wait) * 1_000}

  defp choose_retry(_request, %Req.Response{status: status}), do: status == 429 or status >= 500
  defp choose_retry(_request, %{__exception__: true}), do: true

  defp read_reply({:ok, %Req.Response{body: %{"ok" => true, "result" => result}}}),
    do: {:ok, result}

  defp read_reply({:ok, %Req.Response{body: %{"error_code" => code, "description" => why}}}),
    do: {:error, {:telegram, code, why}}

  defp read_reply({:ok, %Req.Response{status: status}}), do: {:error, {:status, status}}
  defp read_reply({:error, reason}), do: {:error, reason}

  @doc """
  Like `request/2`, with the bot token, `:api_url` and `:req_options` of `workspace`.
  `req_options` are merged into this request alone.
  """
  @spec request_in(Workspace.t(), String.t(), map(), keyword()) ::
          {:ok, term()} | {:error, error()}
  def request_in(
        %Workspace{channel: %Channel{options: options}, installation: installation},
        method,
        params,
        req_options \\ []
      ) do
    request(method,
      token: installation.token,
      params: params,
      api_url: Keyword.get(options, :api_url, @api),
      req_options:
        options
        |> Keyword.get(:req_options, [])
        |> Keyword.merge(req_options)
    )
  end

  @doc """
  Replaces the text and buttons of message `:id` in the chat `:room` with `message`. Returns `:ok`
  when the message shows that already. `:req_options` are merged into the request. `[]` unless
  set.
  """
  @spec edit_message(Workspace.t(), map(),
          room: String.t(),
          id: String.t(),
          req_options: keyword()
        ) :: :ok | {:error, error()}
  def edit_message(workspace, message, opts) do
    params = Map.merge(message, locate(opts))

    workspace
    |> request_in("editMessageText", params, Keyword.get(opts, :req_options, []))
    |> read_edited()
  end

  defp locate(opts) do
    id = Keyword.fetch!(opts, :id)
    %{chat_id: Keyword.fetch!(opts, :room), message_id: String.to_integer(id)}
  end

  defp read_edited({:ok, _message}), do: :ok

  defp read_edited({:error, {:telegram, 400, "Bad Request: message is not modified" <> _rest}}),
    do: :ok

  defp read_edited({:error, reason}), do: {:error, reason}

  @doc """
  Deletes message `id` from the chat `room`. Always returns `:ok`: a message that's gone already
  needs nothing, and Telegram doesn't let a bot delete one older than 48 hours.
  """
  @spec delete_message(Workspace.t(), String.t(), String.t()) :: :ok
  def delete_message(workspace, room, id) do
    params = %{chat_id: room, message_id: String.to_integer(id)}
    _deleted = request_in(workspace, "deleteMessage", params)
    :ok
  end

  @doc """
  Shows `emoji` as the bot's reactions to message `:id` in the chat `:room`, in place of its last
  ones. An empty list removes them. Always returns `:ok`: a reaction only shows where things stand.
  """
  @spec react(Workspace.t(), [String.t()], room: String.t(), id: String.t()) :: :ok
  def react(workspace, emoji, opts) do
    reaction = for one <- emoji, do: %{type: "emoji", emoji: one}

    params =
      opts
      |> locate()
      |> Map.put(:reaction, reaction)

    _reacted = request_in(workspace, "setMessageReaction", params)
    :ok
  end

  @doc """
  Returns Telegram's error in words.

      WardrikTelegram.API.describe_error({:telegram, 401, "Unauthorized"})
      #=> "Unauthorized (401)"
  """
  @spec describe_error(error()) :: String.t()
  def describe_error({:telegram, code, why}), do: "#{why} (#{code})"
  def describe_error({:status, status}), do: "HTTP status #{status}"
  def describe_error(%{__exception__: true} = error), do: Exception.message(error)
end
