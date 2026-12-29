defmodule WardrikDaemon.CLI.Channels do
  @moduledoc false

  alias WardrikDaemon.CLI.Command
  alias WardrikDaemon.CLI.Context
  alias WardrikDaemon.CLI.Table

  @group "Channels"
  @owner [org: :string]
  @secrets [token: "token", signing_secret: "signing_secret", app_token: "app_token"]

  @doc "Returns the commands on the chat apps that orgs and the deployment save."
  @spec commands() :: [Command.t()]
  def commands do
    [
      %Command{
        name: "channel ls",
        group: @group,
        switches: @owner,
        summary: "the chat apps an org or the deployment saved",
        run: &list/3
      },
      %Command{
        name: "channel save",
        group: @group,
        arguments: "NAME",
        switches:
          [
            type: :string,
            token: :string,
            signing_secret: :string,
            app_token: :string,
            domain: :keep,
            member: :keep,
            direct: :string
          ] ++ @owner,
        count: 1,
        summary: "save a chat app and start it, or replace it",
        details: [
          "--org ORG saves it for that org's agents, and --org deployment for every org's.",
          "--type is the kind of chat app: slack, discord or telegram. It is slack unless given.",
          "--token, --signing-secret and --app-token name the owner's secrets in the vault. Seal",
          "the token and the app token for api_key, and the signing secret for signing_secret.",
          "Each --domain DOMAIN=ORG makes that email domain's members users in ORG, and each",
          "--member ID=user:ORG/@NAME makes a member that user. An org's chat app maps only to it.",
          "--direct names the agent that answers direct messages.",
          "To make it available to an agent, add NAME to its channels. The HTTP API takes the",
          "other options."
        ],
        run: &save/3
      },
      %Command{
        name: "channel rm",
        group: @group,
        arguments: "NAME",
        switches: @owner,
        count: 1,
        summary: "remove a chat app an org or the deployment saved, and stop it",
        run: &remove/3
      }
    ]
  end

  defp list([], flags, cx) do
    input = %{"owner" => Context.owner(cx, flags, cx.org)}

    with {:ok, %{"channels" => channels} = answer} <- Context.call(cx, "channels.list", input) do
      Table.show(cx, answer,
        header: ["CHANNEL", "TYPE", "SOURCE", "AGENTS"],
        rows: Enum.map(channels, &build_row/1),
        empty: "No channels saved."
      )
    end
  end

  defp build_row(%{"name" => name, "type" => type, "source" => source, "agents" => agents}),
    do: [name, type, source, Enum.map_join(agents, ", ", & &1["name"])]

  defp save([name], flags, cx) do
    with {:ok, domains} <- Context.read_pairs(flags, :domain),
         {:ok, members} <- Context.read_pairs(flags, :member) do
      input =
        %{"owner" => Context.owner(cx, flags, cx.org), "name" => name}
        |> Map.put("type", Map.get(flags, :type, "slack"))
        |> put_secrets(flags)
        |> Context.put("direct", flags[:direct])
        |> put_map("domains", domains)
        |> put_map("members", members)

      put(name, input, cx)
    end
  end

  defp put_secrets(input, flags) do
    Enum.reduce(@secrets, input, fn {switch, field}, input ->
      Context.put(input, field, flags[switch])
    end)
  end

  defp put_map(input, _field, []), do: input
  defp put_map(input, field, pairs), do: Map.put(input, field, Map.new(pairs))

  defp put(name, input, cx) do
    with {:ok, answer} <- Context.call(cx, "channels.put", input),
         do:
           Context.report_done(
             cx,
             answer,
             "Saved #{name}, and started it. Agents use it with channels: [#{name}]."
           )
  end

  defp remove([name], flags, cx) do
    input = %{"owner" => Context.owner(cx, flags, cx.org), "name" => name}

    with {:ok, answer} <- Context.call(cx, "channels.remove", input),
         do: Context.report_done(cx, answer, "Removed #{name}, and stopped it.")
  end
end
