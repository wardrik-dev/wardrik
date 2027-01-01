defmodule WardrikWeb.SecretForm do
  @moduledoc """
  The form in a conversation where a person saves a secret that an agent asked for with its tool
  `secret_request`. The agent names the secret, and the person types only the value.

  `WardrikWeb.Timeline` draws the form at the step of the call:

      <.live_component module={WardrikWeb.SecretForm} id="item-1-secret" secret={secret} sealed={false} />

    * `:secret` - the secret's `"name"`, `"purpose"` and `"owner"`.
    * `:sealed` - whether the owner has the secret already. The component then says so, with a button
      that opens the form to replace the value.

  The value never reaches the agent or the conversation. The component sends the page's process
  `{WardrikWeb.SecretForm, id, secret, value}`. The timeline saves the value with `secrets.put` as
  the person who reads the page, so the person needs the right to save the owner's secrets. Then the
  timeline tells the agent that the secret is saved, and the agent goes on with its work.

  The field is named `password`, because Phoenix leaves parameters with that name out of its logs.
  """

  use Phoenix.LiveComponent

  @impl true
  def mount(socket), do: {:ok, assign(socket, :error, nil)}

  @impl true
  def update(assigns, socket) do
    socket = assign(socket, assigns)
    {:ok, assign_new(socket, :state, fn %{sealed: sealed} -> choose_state(sealed) end)}
  end

  defp choose_state(true), do: :saved
  defp choose_state(false), do: :open

  @doc "Shows in the form with the given ID that the secret is saved."
  @spec confirm(String.t()) :: :ok
  def confirm(id), do: send_update(__MODULE__, id: id, state: :saved, error: nil)

  @doc "Opens the form with the given ID again, and shows why the secret wasn't saved."
  @spec refuse(String.t(), String.t()) :: :ok
  def refuse(id, why), do: send_update(__MODULE__, id: id, state: :open, error: why)

  @impl true
  def handle_event("save", %{"password" => value}, socket) do
    %{id: id, secret: secret} = socket.assigns
    send(self(), {__MODULE__, id, secret, String.trim(value)})
    {:noreply, assign(socket, state: :saving, error: nil)}
  end

  def handle_event("replace", _params, socket), do: {:noreply, assign(socket, :state, :open)}

  @impl true
  def render(assigns) do
    ~H"""
    <div class={["ask secret", @state == :saved && "saved"]} id={@id}>
      <div :if={@state == :saved} class="why" role="status">
        {@secret["name"]} is saved and sealed in the vault
      </div>
      <button
        :if={@state == :saved}
        class="btn"
        type="button"
        phx-click="replace"
        phx-target={@myself}
      >
        Replace
      </button>
      <div :if={@state != :saved} class="why">
        <label for={"#{@id}-value"}>Save {@secret["name"]}</label>
      </div>
      <form
        :if={@state != :saved}
        id={"#{@id}-form"}
        phx-submit="save"
        phx-target={@myself}
      >
        <input
          id={"#{@id}-value"}
          type="password"
          name="password"
          aria-describedby={"#{@id}-why"}
          required
          autocomplete="off"
          disabled={@state == :saving}
        />
        <button class="btn primary" disabled={@state == :saving}>
          {if(@state == :saving, do: "Saving…", else: "Save")}
        </button>
      </form>
      <p :if={@error} class="sub" role="alert">{@error}</p>
      <div :if={@state != :saved} class="sub" id={"#{@id}-why"}>
        The value is sealed in the vault. No agent or model ever sees it, it isn't kept in this
        chat, and nobody can read it back. {describe_use(@secret["owner"])}
      </div>
    </div>
    """
  end

  defp describe_use(owner) do
    if String.contains?(owner, "/@"),
      do: "Only the agents of one person can use the secret.",
      else: "Agents that work for other people can use the secret too."
  end
end
