defmodule WardrikDiscord.Answers do
  @moduledoc """
  Handles presses of the buttons `WardrikDiscord.Waiting` posts.

    * Approve and Deny call `Wardrik.Chat.decide/2`, then show who decided under the call, in place
      of the buttons.
    * Approve with a note and Deny with a note open a form for the note first. The note goes to
      the agent with the decision.
    * For a call that asks for a phrase, Approve opens a form where the person types the phrase,
      and a note if they like.
    * Show link gives only the person who pressed it a Sign in button, and the code for a
      device sign-in. The call goes on once they've signed in.
  """

  alias Wardrik.Chat.Answer
  alias Wardrik.Chat.Workspace
  alias Wardrik.Error
  alias WardrikDiscord.Components
  alias WardrikDiscord.Interaction
  alias WardrikDiscord.Payloads
  alias WardrikDiscord.Text

  @note "note"
  @phrase "phrase"

  @doc "Handles a press of a waiting call's button, or a submitted note."
  @spec answer(Workspace.t(), map(), keyword()) :: :ok | :ignored
  def answer(workspace, %{"data" => %{"custom_id" => "wardrik_" <> pressed}} = interaction, _opts) do
    case String.split(pressed, ":", parts: 2) do
      [action, key] -> handle_press(workspace, interaction, action: action, key: key)
      _unknown -> :ignored
    end
  end

  defp handle_press(workspace, interaction, opts) do
    case Payloads.fetch(workspace, opts[:key]) do
      {:ok, button} -> act(opts[:action], workspace, interaction, button: button, key: opts[:key])
      :error -> Interaction.tell(workspace, interaction, "This call isn't waiting anymore.")
    end
  end

  defp act(action, workspace, interaction, opts) when action in ["approve_note", "deny_note"] do
    verb = if action == "approve_note", do: "approve", else: "deny"

    title = if verb == "approve", do: "Approve with a note", else: "Deny with a note"
    form = build_form("wardrik_#{verb}:#{opts[:key]}", title, [note_input()])
    Interaction.open_form(workspace, interaction, form)
  end

  defp act("approve_phrase", workspace, interaction, opts) do
    phrase =
      build_input("Type #{opts[:button]["p"]} to approve", @phrase,
        style: 1,
        required: true,
        max_length: 200
      )

    form = build_form("wardrik_approve:#{opts[:key]}", "Approve", [phrase, note_input()])
    Interaction.open_form(workspace, interaction, form)
  end

  defp act("link", workspace, interaction, opts) do
    button = opts[:button]
    member = Interaction.member(interaction)

    with {:ok, scope} <- Workspace.member_scope(workspace, member),
         {:ok, %Wardrik.Authorization{} = authorization} <-
           Wardrik.Agent.authorization(scope, describe_call(button)) do
      Interaction.show(workspace, interaction, sign_in(authorization))
    else
      {:error, %Error{message: message}} -> Interaction.tell(workspace, interaction, message)
      {:error, why} -> Interaction.tell(workspace, interaction, why)
    end
  end

  defp act(action, workspace, interaction, opts) when action in ["approve", "deny"] do
    button = opts[:button]
    member = Interaction.member(interaction)
    note = Interaction.read_input(interaction, @note)

    answer = %Answer{
      member: member,
      agent: button["g"],
      conversation: button["c"],
      interrupt: button["i"],
      asked_by: button["a"],
      decision: decide(action, note),
      phrase: Interaction.read_input(interaction, @phrase)
    }

    case Wardrik.Chat.decide(workspace, answer) do
      {:ok, _decision} ->
        :ok = Payloads.delete(workspace, opts[:key])

        shown =
          show_decided(interaction, action: action, name: button["n"], member: member, note: note)

        Interaction.update(workspace, interaction, shown)

      {:error, message} ->
        Interaction.tell(workspace, interaction, message)
    end
  end

  defp act(_action, _workspace, _interaction, _opts), do: :ignored

  defp build_form(custom_id, title, inputs),
    do: %{custom_id: custom_id, title: title, components: inputs}

  defp note_input,
    do: build_input("A note for the agent", @note, style: 2, required: false, max_length: 1_000)

  defp build_input(label, custom_id, opts) do
    component =
      opts
      |> Map.new()
      |> Map.merge(%{type: 4, custom_id: custom_id})

    %{type: 18, label: label, component: component}
  end

  defp decide("approve", note), do: {:approve, note}
  defp decide("deny", note), do: {:deny, note}

  defp describe_call(%{"c" => conversation} = button) when is_binary(conversation),
    do: [agent: button["g"], interrupt: button["i"], conversation: conversation]

  defp describe_call(button), do: [agent: button["g"], interrupt: button["i"]]

  defp show_decided(interaction, opts) do
    verb = if opts[:action] == "approve", do: "Approved", else: "Denied"
    said = if opts[:note], do: ": " <> Text.escape(opts[:note]), else: ""
    line = "-# #{verb} #{Text.code(opts[:name])} by <@#{opts[:member].id}>#{said}"
    content = get_in(interaction, ["message", "content"]) || ""

    %{content: Text.clip(content <> "\n" <> line, 2_000), components: []}
  end

  defp sign_in(%Wardrik.Authorization{url: url, code: code}) do
    %{
      content: describe_sign_in(code),
      components: [Components.row([Components.link("Sign in", url)])]
    }
  end

  defp describe_sign_in(nil),
    do: "Sign in, and the call goes on once you're done. Only you see this."

  defp describe_sign_in(code),
    do:
      "Sign in with the code #{Text.code(code)}, and the call goes on once you're done. Only you see this."
end
