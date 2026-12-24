defmodule WardrikDiscord.Interaction do
  @moduledoc """
  Answers Discord's interactions: presses of the bot's buttons and menus, and submitted forms.

  Discord waits three seconds for an answer, and tells the person the interaction failed without
  one. Each handler answers once: by changing the message the button is on, by telling only the
  person who pressed, or by opening a form.
  """

  alias Wardrik.Chat.Member
  alias Wardrik.Chat.Workspace
  alias WardrikDiscord.API

  require Logger

  @private 64

  @doc "Returns the member who pressed the button or sent the form."
  @spec member(map()) :: Member.t()
  def member(%{"member" => %{"user" => user} = member}), do: build_member(user, member["nick"])
  def member(%{"user" => user}), do: build_member(user, nil)

  @doc "Returns the member who wrote `message`, with the name the server shows for them."
  @spec author(map()) :: Member.t()
  def author(%{"author" => author} = message),
    do: build_member(author, get_in(message, ["member", "nick"]))

  defp build_member(user, nick) do
    name = Enum.find([nick, user["global_name"], user["username"]], &(is_binary(&1) and &1 != ""))
    %Member{id: user["id"], name: name}
  end

  @doc "Answers `interaction` with nothing to show, leaving the message as it is."
  @spec acknowledge(Workspace.t(), map()) :: :ok
  def acknowledge(workspace, interaction), do: respond(workspace, interaction, %{type: 6})

  @doc "Answers `interaction` with `text`, which only the person who pressed sees."
  @spec tell(Workspace.t(), map(), String.t()) :: :ok
  def tell(workspace, interaction, text),
    do: respond(workspace, interaction, %{type: 4, data: %{content: text, flags: @private}})

  @doc "Answers `interaction` with `message`, a message's content and components, which only the person who pressed sees."
  @spec show(Workspace.t(), map(), map()) :: :ok
  def show(workspace, interaction, message) do
    data =
      message
      |> put_quiet()
      |> Map.put(:flags, @private)

    respond(workspace, interaction, %{type: 4, data: data})
  end

  @doc """
  Answers `interaction` that its answer will follow, which only the person who used it sees. Give
  the answer with `follow/3` within 15 minutes.
  """
  @spec defer(Workspace.t(), map()) :: :ok
  def defer(workspace, interaction),
    do: respond(workspace, interaction, %{type: 5, data: %{flags: @private}})

  @doc "Gives the answer to `interaction` that `defer/2` promised: `message`'s content and components."
  @spec follow(Workspace.t(), map(), map()) :: :ok
  def follow(workspace, %{"application_id" => app, "token" => token}, message) do
    path = "/webhooks/#{app}/#{token}/messages/@original"

    with {:error, reason} <- API.request_in(workspace, :patch, path, body: put_quiet(message)) do
      Logger.warning("Discord didn't take an answer to a command: #{API.describe_error(reason)}")
    end

    :ok
  end

  @doc "Answers `interaction` by replacing the message its button is on with `message`."
  @spec update(Workspace.t(), map(), map()) :: :ok
  def update(workspace, interaction, message),
    do: respond(workspace, interaction, %{type: 7, data: put_quiet(message)})

  @doc "Answers `interaction` by opening `form`, a modal's `custom_id`, `title` and `components`."
  @spec open_form(Workspace.t(), map(), map()) :: :ok
  def open_form(workspace, interaction, form),
    do: respond(workspace, interaction, %{type: 9, data: form})

  @doc """
  Returns the value of the text input `custom_id` in a submitted form, trimmed, or `nil` if it's
  empty or missing.
  """
  @spec read_input(map(), String.t()) :: String.t() | nil
  def read_input(%{"data" => %{"components" => components}}, custom_id) do
    components
    |> Enum.flat_map(&list_inputs/1)
    |> Enum.find_value(&read_value(&1, custom_id))
  end

  def read_input(_interaction, _custom_id), do: nil

  defp list_inputs(%{"component" => input}), do: [input]
  defp list_inputs(%{"components" => inputs}), do: inputs
  defp list_inputs(_other), do: []

  defp read_value(%{"custom_id" => custom_id, "value" => value}, custom_id)
       when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      text -> text
    end
  end

  defp read_value(_input, _custom_id), do: nil

  @doc "Ignores a press of a button this channel doesn't know."
  @spec answer(Workspace.t(), map(), keyword()) :: :ignored
  def answer(_workspace, _interaction, _opts), do: :ignored

  defp put_quiet(message), do: Map.put(message, :allowed_mentions, %{parse: []})

  defp respond(workspace, %{"id" => id, "token" => token}, body) do
    path = "/interactions/#{id}/#{token}/callback"

    with {:error, reason} <- API.request_in(workspace, :post, path, body: body) do
      Logger.warning("Discord didn't take an answer to a button: #{API.describe_error(reason)}")
    end

    :ok
  end
end
