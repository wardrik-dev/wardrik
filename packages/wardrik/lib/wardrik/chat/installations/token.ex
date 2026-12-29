defmodule Wardrik.Chat.Installations.Token do
  @moduledoc """
  The single installation a channel's `token:` makes, in the workspace that token reaches.

  An installation is one workspace that added your chat app: see [Chat apps](chat.md). For an app
  that many workspaces add, use `Wardrik.Chat.Installations.Stored`.

      slack: {WardrikSlack, token: "xoxb-...", owner: "acme", identities: {MyApp.ChatMembers, []}}

  Adding another installation returns an error.
  """

  @behaviour Wardrik.Channel.Installations

  alias Wardrik.Channel.Installation
  alias Wardrik.Channel.Installations.Request

  @impl Wardrik.Channel.Installations
  def fetch(%Request{channel: channel, workspace: workspace}, config) do
    {:ok,
     %Installation{
       channel: channel,
       workspace: workspace,
       owner: Keyword.fetch!(config, :owner),
       token: Keyword.fetch!(config, :token)
     }}
  end

  @impl Wardrik.Channel.Installations
  def list_installations(%Request{channel: channel, owner: owner}, config) do
    if Keyword.fetch!(config, :owner) == owner,
      do: [elem(fetch(%Request{channel: channel, workspace: "*"}, config), 1)],
      else: []
  end

  @impl Wardrik.Channel.Installations
  def put(%Installation{channel: channel}, _config),
    do: {:error, "#{channel} is added with its token, and in no other way."}

  @impl Wardrik.Channel.Installations
  def delete(%Request{}, _config), do: :ok
end
