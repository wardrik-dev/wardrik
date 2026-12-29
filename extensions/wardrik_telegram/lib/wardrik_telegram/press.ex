defmodule WardrikTelegram.Press do
  @moduledoc """
  Answers a press of one of the bot's buttons, which Telegram calls a callback query.

  The button shows that it's working until the bot answers. Each handler answers once: with
  nothing to show, or with a notice that only the person who pressed sees.
  """

  alias Wardrik.Chat.Member
  alias Wardrik.Chat.Workspace
  alias WardrikTelegram.API
  alias WardrikTelegram.Text

  require Logger

  @longest 200

  @doc "Returns the member who pressed the button, or who wrote the message."
  @spec member(map()) :: Member.t()
  def member(%{"from" => %{"id" => id} = user}) do
    name =
      [user["first_name"], user["last_name"]]
      |> Enum.reject(&is_nil/1)
      |> Enum.join(" ")

    %Member{id: to_string(id), name: name}
  end

  @doc "Returns `member`'s name as a link to them, in HTML. The link pings them."
  @spec mention(Member.t()) :: String.t()
  def mention(%Member{id: id, name: name}),
    do: ~s(<a href="tg://user?id=#{id}">#{Text.escape(name)}</a>)

  @doc "Returns the chat and the ID of the message whose button was pressed, as `:room` and `:id`."
  @spec locate(map()) :: [room: String.t(), id: String.t()]
  def locate(%{"message" => %{"chat" => %{"id" => room}, "message_id" => id}}),
    do: [room: to_string(room), id: to_string(id)]

  @doc "Answers `query` with nothing to show."
  @spec acknowledge(Workspace.t(), map()) :: :ok
  def acknowledge(workspace, query), do: respond(workspace, query, %{})

  @doc "Answers `query` with `text`, which only the person who pressed sees, until they close it."
  @spec tell(Workspace.t(), map(), String.t()) :: :ok
  def tell(workspace, query, text),
    do: respond(workspace, query, %{text: Text.clip(text, @longest), show_alert: true})

  @doc "Answers `query`, and replaces the message whose button was pressed with `message`."
  @spec update(Workspace.t(), map(), map()) :: :ok
  def update(workspace, query, message) do
    :ok = acknowledge(workspace, query)
    place = locate(query)

    workspace
    |> API.edit_message(message, place)
    |> log_refusal()
  end

  @doc "Answers `query` with `message`, which only the person who pressed sees, in the chat."
  @spec show(Workspace.t(), map(), map()) :: :ok
  def show(workspace, %{"id" => id} = query, message) do
    :ok = acknowledge(workspace, query)
    params = Map.put(message, :ephemeral_message_parameters, %{callback_query_id: id})

    workspace
    |> API.request_in("sendMessage", params)
    |> log_refusal()
  end

  defp respond(workspace, %{"id" => id}, params) do
    workspace
    |> API.request_in("answerCallbackQuery", Map.put(params, :callback_query_id, id))
    |> log_refusal()
  end

  defp log_refusal({:error, reason}),
    do:
      Logger.warning("Telegram didn't take an answer to a button: #{API.describe_error(reason)}")

  defp log_refusal(_taken), do: :ok
end
