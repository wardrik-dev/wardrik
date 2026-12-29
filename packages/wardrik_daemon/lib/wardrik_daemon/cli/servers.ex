defmodule WardrikDaemon.CLI.Servers do
  @moduledoc false

  alias WardrikDaemon.CLI.Command
  alias WardrikDaemon.CLI.Context
  alias WardrikDaemon.CLI.Table
  alias WardrikDaemon.CLI.Terminal

  @owner [org: :string, user: :string]
  @poll 250

  @doc "Returns the commands on MCP servers, notify targets, OAuth apps and connections."
  @spec commands() :: [Command.t()]
  def commands do
    [
      %Command{
        name: "server ls",
        group: "MCP servers",
        switches: @owner,
        summary: "the MCP servers an owner added for their agents",
        run: &servers/3
      },
      %Command{
        name: "server save",
        group: "MCP servers",
        arguments: "NAME",
        switches:
          [
            url: :string,
            secret: :string,
            oauth: :boolean,
            scope: :keep,
            broker: :string,
            only: :string,
            trusted: :boolean
          ] ++ @owner,
        count: 1,
        summary: "add an MCP server at --url for an owner's agents, or replace it",
        details: [
          "Its agents sign in with the owner's --secret NAME from the vault, with --oauth, asking",
          "for each --scope, with the --broker CREDENTIAL that the deployment's broker gives, or",
          "with nothing. --only names the tools they take, with commas.",
          "With --trusted, agents that read its results can still call gated tools without",
          "approval. Without it, those calls wait for a person. Only an admin or operator can set it.",
          "Agents reach it as NAME/* in their tools. Saving a server with the name of one the",
          "owner has replaces it."
        ],
        run: &save_server/3
      },
      %Command{
        name: "server rm",
        group: "MCP servers",
        arguments: "NAME",
        switches: @owner,
        count: 1,
        summary: "remove an MCP server an owner added",
        run: &remove/3
      },
      %Command{
        name: "notify ls",
        group: "Notify targets",
        switches: @owner,
        summary: "the webhooks and rooms an owner's agents' notices reach",
        run: &targets/3
      },
      %Command{
        name: "notify save",
        group: "Notify targets",
        arguments: "NAME",
        switches: [url: :string, secret: :string, channel: :string, room: :string] ++ @owner,
        count: 1,
        summary: "add a webhook or a room for an owner's agents' notices, or replace it",
        details: [
          "Give --url for a webhook, or --channel and --room for a room in one of the channels.",
          "--secret names the owner's secret in the vault, sealed for signing_secret, that signs",
          "each notice to a webhook. Agents route to the target with notify: NAME. Saving a target",
          "with the name of one the owner has replaces it."
        ],
        run: &save_target/3
      },
      %Command{
        name: "notify rm",
        group: "Notify targets",
        arguments: "NAME",
        switches: @owner,
        count: 1,
        summary: "remove a webhook or a room an owner added",
        run: &target_removed/3
      },
      %Command{
        name: "provider ls",
        group: "OAuth apps",
        switches: @owner,
        summary: "the OAuth apps an owner's people sign in with",
        run: &providers/3
      },
      %Command{
        name: "provider save",
        group: "OAuth apps",
        arguments: "NAME",
        switches:
          [
            issuer: :string,
            resource: :string,
            authorization_endpoint: :string,
            token_endpoint: :string,
            client_id: :string,
            secret: :string,
            scope: :keep,
            flow: :string
          ] ++ @owner,
        count: 1,
        summary: "add an OAuth app an owner's people sign in to NAME with, or replace it",
        details: [
          "Give its --issuer, its --resource, or both --authorization-endpoint and",
          "--token-endpoint, and its --client-id. --secret names the owner's secret in the vault,",
          "sealed for client_secret. --flow device signs people in with a code. Saving an app",
          "with the name of one the owner has replaces it."
        ],
        run: &save_provider/3
      },
      %Command{
        name: "provider rm",
        group: "OAuth apps",
        arguments: "NAME",
        switches: @owner,
        count: 1,
        summary: "remove an OAuth app an owner added",
        run: &provider_removed/3
      },
      %Command{
        name: "connection ls",
        group: "Connections",
        summary: "the accounts you can connect, and which you hold",
        run: &connections/3
      },
      %Command{
        name: "connection connect",
        group: "Connections",
        arguments: "PROVIDER",
        count: 1,
        summary: "sign in to an account, for your agents to use",
        details: [
          "A device sign-in shows a code to enter at the provider. It waits until the sign-in is",
          "granted, declined or expired. A browser sign-in asks for the code its page shows."
        ],
        run: &connect/3
      },
      %Command{
        name: "connection pair",
        group: "Connections",
        arguments: "PROVIDER CODE",
        count: 2,
        summary: "finish signing in with the code the sign-in page showed",
        run: &pair/3
      },
      %Command{
        name: "connection disconnect",
        group: "Connections",
        arguments: "PROVIDER",
        count: 1,
        summary: "forget your account",
        run: &disconnect/3
      }
    ]
  end

  defp owner(cx, flags), do: Context.owner(cx, flags, cx.org)

  defp servers([], flags, cx) do
    with {:ok, %{"servers" => servers} = answer} <-
           Context.call(cx, "servers.list", %{"owner" => owner(cx, flags)}) do
      Table.show(cx, answer,
        header: ["SERVER", "URL", "SIGNS IN WITH"],
        rows: for(server <- servers, do: [server["name"], server["url"], server["auth"]]),
        empty: "No servers added."
      )
    end
  end

  defp save_server([name], %{url: url} = flags, cx) do
    server = %{"owner" => owner(cx, flags), "name" => name, "url" => url, "auth" => auth(flags)}

    input =
      server
      |> Context.put("only", only(flags[:only]))
      |> Context.put("trusted", flags[:trusted])

    with {:ok, answer} <- Context.call(cx, "servers.put", input),
         do: Context.report_done(cx, answer, describe_saved(name, server["owner"], answer))
  end

  defp save_server([_name], _flags, _cx), do: {:error, "Give the server's --url."}

  defp describe_saved(name, owner, %{"authorization" => %{"url" => url}}),
    do: "Saved #{name}. Agents reach it as #{name}/*. Sign in to it for #{owner} at #{url}"

  defp describe_saved(name, _owner, _answer), do: "Saved #{name}. Agents reach it as #{name}/*."

  defp auth(%{secret: secret}), do: %{"secret" => %{"name" => secret}}
  defp auth(%{oauth: true} = flags), do: %{"oauth" => %{"scopes" => List.wrap(flags[:scope])}}
  defp auth(%{broker: credential}), do: %{"broker" => %{"credential" => credential}}
  defp auth(_flags), do: %{"none" => %{}}

  defp only(nil), do: nil
  defp only(tools), do: String.split(tools, ",", trim: true)

  defp remove([name], flags, cx) do
    input = %{"owner" => owner(cx, flags), "name" => name}

    with {:ok, answer} <- Context.call(cx, "servers.remove", input),
         do: Context.report_done(cx, answer, "Removed #{name}.")
  end

  defp targets([], flags, cx) do
    with {:ok, %{"targets" => targets} = answer} <-
           Context.call(cx, "notify_targets.list", %{"owner" => owner(cx, flags)}) do
      Table.show(cx, answer,
        header: ["TARGET", "KIND", "PLACE"],
        rows: for(target <- targets, do: [target["name"], target["kind"], show_place(target)]),
        empty: "No notify targets."
      )
    end
  end

  defp show_place(%{"channel" => channel, "room" => room}), do: "#{channel}:#{room}"
  defp show_place(target), do: target["url"]

  defp save_target([name], %{channel: channel, room: room} = flags, cx),
    do: put_target(name, %{"channel" => channel, "room" => room}, flags, cx)

  defp save_target([name], %{url: url} = flags, cx) do
    webhook =
      Context.put(%{"url" => url}, "secret", flags[:secret] && %{"name" => flags[:secret]})

    put_target(name, webhook, flags, cx)
  end

  defp save_target([_name], _flags, _cx),
    do: {:error, "Give the webhook's --url, or the room's --channel and --room."}

  defp put_target(name, target, flags, cx) do
    input = Map.merge(target, %{"owner" => owner(cx, flags), "name" => name})

    with {:ok, answer} <- Context.call(cx, "notify_targets.put", input),
         do:
           Context.report_done(
             cx,
             answer,
             "Saved #{name}. Agents route to it with notify: #{name}."
           )
  end

  defp target_removed([name], flags, cx) do
    input = %{"owner" => owner(cx, flags), "name" => name}

    with {:ok, answer} <- Context.call(cx, "notify_targets.remove", input),
         do: Context.report_done(cx, answer, "Removed #{name}.")
  end

  defp providers([], flags, cx) do
    with {:ok, %{"providers" => providers} = answer} <-
           Context.call(cx, "providers.list", %{"owner" => owner(cx, flags)}) do
      Table.show(cx, answer,
        header: ["PROVIDER", "OWNER", "SIGNS IN AT"],
        rows:
          for(
            provider <- providers,
            do: [provider["name"], provider["owner"], signs_in_at(provider)]
          ),
        empty: "No OAuth apps."
      )
    end
  end

  defp signs_in_at(provider),
    do: provider["issuer"] || provider["resource"] || provider["authorization_endpoint"]

  defp save_provider([name], flags, cx) do
    fields =
      for key <- [:issuer, :resource, :authorization_endpoint, :token_endpoint, :client_id, :flow],
          value = flags[key],
          value != nil,
          into: %{},
          do: {Atom.to_string(key), value}

    input =
      %{"owner" => owner(cx, flags), "name" => name}
      |> Map.merge(fields)
      |> Context.put("scopes", flags[:scope] && List.wrap(flags[:scope]))
      |> Context.put("client_secret", flags[:secret] && %{"name" => flags[:secret]})

    with {:ok, answer} <- Context.call(cx, "providers.put", input),
         do: Context.report_done(cx, answer, "Saved #{name}. People sign in to #{name} with it.")
  end

  defp provider_removed([name], flags, cx) do
    input = %{"owner" => owner(cx, flags), "name" => name}

    with {:ok, answer} <- Context.call(cx, "providers.remove", input),
         do: Context.report_done(cx, answer, "Removed #{name}.")
  end

  defp connections([], _flags, cx) do
    with {:ok, %{"connections" => connections} = answer} <-
           Context.call(cx, "connections.list", %{}) do
      Table.show(cx, answer,
        header: ["ACCOUNT", "CONNECTED"],
        rows:
          for(
            connection <- connections,
            do: [connection["provider"], hold(connection["connected"])]
          ),
        empty: "No accounts are offered."
      )
    end
  end

  defp hold(true), do: "yes"
  defp hold(_connected), do: "no"

  defp connect([provider], _flags, cx) do
    with {:ok, answer} <- Context.call(cx, "connections.connect", %{"provider" => provider}) do
      if cx.json?, do: Context.show(cx, answer, & &1), else: signing_in(cx, provider, answer)
    end
  end

  defp signing_in(cx, provider, %{"connected" => true}),
    do: Context.puts(cx, "#{provider} is connected already.")

  # The provider's own code: it's entered there, and the grant comes to the daemon.
  defp signing_in(cx, provider, %{"authorization" => %{"url" => url, "code" => code}}) do
    Context.puts(cx, [
      "Sign in to #{provider} at ",
      Owl.Data.tag(url, :cyan),
      " with the code ",
      Owl.Data.tag(code, :cyan)
    ])

    signed_in =
      Terminal.spinning(cx.terminal, "Waiting for you to sign in", fn -> grant(cx, provider) end)

    with :ok <- signed_in, do: Context.puts(cx, "Connected #{provider}.")
  end

  defp signing_in(cx, provider, %{"authorization" => %{"url" => url}}) do
    Context.puts(cx, ["Sign in to #{provider} at ", Owl.Data.tag(url, :cyan)])

    if cx.terminal.input?,
      do: pairing(cx, provider),
      else:
        Context.puts(
          cx,
          "Then finish with the code the page shows: #{cx.program} connection pair #{provider} CODE"
        )
  end

  # Waits while the sign-in is under way. It ends once granted, refused or expired.
  defp grant(cx, provider) do
    with {:ok, %{"connections" => connections}} <- Context.call(cx, "connections.list", %{}) do
      case Enum.find(connections, &(&1["provider"] == provider)) do
        %{"connected" => true} ->
          :ok

        %{"signing_in" => true} ->
          Process.sleep(@poll)
          grant(cx, provider)

        _ended ->
          {:error, "The sign-in to #{provider} ended without connecting it. Connect again."}
      end
    end
  end

  # The daemon counts wrong codes, and ends the sign-in after its last.
  defp pairing(cx, provider) do
    case Terminal.ask(cx.terminal, "Code from the page: ") do
      nil ->
        {:error, "No code given. Finish with: #{cx.program} connection pair #{provider} CODE"}

      code ->
        retry(pair_with(cx, provider, code), cx, provider)
    end
  end

  defp pair_with(cx, provider, code), do: pair([provider, code], %{}, cx)

  defp retry({:error, why}, cx, provider) do
    if why =~ "has ended" do
      {:error, why}
    else
      Context.puts(cx, why)
      pairing(cx, provider)
    end
  end

  defp retry(done, _cx, _provider), do: done

  defp pair([provider, code], _flags, cx) do
    input = %{"provider" => provider, "code" => code}

    with {:ok, answer} <- Context.call(cx, "connections.pair", input),
         do: Context.report_done(cx, answer, "Connected #{provider}.")
  end

  defp disconnect([provider], _flags, cx) do
    with {:ok, answer} <- Context.call(cx, "connections.disconnect", %{"provider" => provider}),
         do: Context.report_done(cx, answer, "Disconnected #{provider}.")
  end
end
