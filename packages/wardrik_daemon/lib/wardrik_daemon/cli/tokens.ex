defmodule WardrikDaemon.CLI.Tokens do
  @moduledoc false

  alias WardrikDaemon.CLI.Command
  alias WardrikDaemon.CLI.Context
  alias WardrikDaemon.CLI.Table
  alias WardrikDaemon.CLI.Terminal

  @units %{"s" => 1, "m" => 60, "h" => 3600, "d" => 86_400}

  @doc "Returns the commands on tokens."
  @spec commands() :: [Command.t()]
  def commands do
    [
      %Command{
        name: "token create",
        group: "Tokens",
        arguments: "NAME",
        switches: [subject: :string, groups: :string, expires: :string],
        count: 1,
        summary: "make a token that acts as --subject, shown once",
        details: [
          "wardrik token create ana-laptop --subject user:acme/@ana --groups eng --expires 30d",
          "--subject is one of: user:ORG/@PERSON for a person, such as user:acme/@ana;",
          "agent:NAME for an agent's own token, such as agent:triage or agent:growth/triage; or",
          "app:ORG for an app that acts for the people of an org, such as app:shop-customers.",
          "Each request with an app token names the person in the Wardrik-User header. Give your",
          "app's users an org of their own.",
          "--groups names the groups, with commas, that bindings may give roles to. --expires",
          "takes s, m, h or d; 30d unless set.",
          "Making one needs the token kind in \"*\". Only the admin makes one for user:admin."
        ],
        run: &create/3
      },
      %Command{
        name: "token ls",
        group: "Tokens",
        summary: "the tokens, never their secrets",
        run: &tokens/3
      },
      %Command{
        name: "token revoke",
        group: "Tokens",
        arguments: "ID",
        count: 1,
        summary: "stop a token working, at once",
        run: &revoke/3
      },
      %Command{
        name: "password",
        group: "Tokens",
        summary: "set the admin's password, which apps connect with in WARDRIK_URL",
        details: [
          "The password is asked for, or read from stdin, so it isn't in your shell's history.",
          "An app connects with it as http://admin:PASSWORD@HOST:4747, with full access.",
          "The last password stops working at once. WARDRIK_PASSWORD sets only the first one."
        ],
        run: &password/3
      }
    ]
  end

  defp create([name], %{subject: written} = flags, cx) do
    with {:ok, expires_in} <- seconds(Map.get(flags, :expires, "30d")),
         {:ok, subject} <- subject(cx, written),
         input = %{"name" => name, "subject" => subject, "expires_in" => expires_in},
         {:ok, answer} <-
           Context.call(cx, "tokens.create", Context.put(input, "groups", groups(flags[:groups]))),
         do: Context.show(cx, answer, &show(cx, &1, written))
  end

  defp create([_name], _flags, _cx),
    do: {:error, "The token needs a --subject. Give one, such as --subject user:acme/@ana."}

  # An agent is named as the other commands name it, and the token acts as its ID.
  defp subject(cx, "agent:" <> name) do
    with {:ok, id} <- Context.agent(cx, name), do: {:ok, "agent:" <> id}
  end

  defp subject(_cx, subject), do: {:ok, subject}

  defp show(cx, token, written) do
    Context.puts(cx, "Made #{token["id"]} for #{written}. It's shown once:")
    Context.puts(cx, token["secret"])
  end

  defp groups(nil), do: nil
  defp groups(groups), do: String.split(groups, ",", trim: true)

  defp seconds(text) do
    with {amount, unit} when amount > 0 <- Integer.parse(text),
         {:ok, seconds} <- Map.fetch(@units, unit) do
      {:ok, amount * seconds}
    else
      _unread -> {:error, "--expires takes a time as 30d, 12h, 90m or 3600s."}
    end
  end

  defp tokens([], _flags, cx) do
    with {:ok, %{"tokens" => tokens} = answer} <- Context.call(cx, "tokens.list", %{}) do
      names = if Enum.any?(tokens, &agent?/1), do: Context.names(cx), else: %{}

      Table.show(cx, answer,
        header: ["ID", "NAME", "SUBJECT", "GROUPS", "EXPIRES"],
        rows:
          for(
            token <- Enum.sort_by(tokens, & &1["expires"]),
            do: [
              token["id"],
              token["name"],
              describe_subject(names, token["subject"]),
              Enum.join(token["groups"], ","),
              token["expires"]
            ]
          ),
        empty: "No tokens."
      )
    end
  end

  defp agent?(token), do: String.starts_with?(token["subject"], "agent:")

  # An agent's token shows the agent by the name people give it, such as agent:triage.
  defp describe_subject(names, "agent:" <> id = subject) do
    case names do
      %{^id => %{"shown" => shown}} -> "agent:" <> shown
      _gone -> subject
    end
  end

  defp describe_subject(_names, subject), do: subject

  defp password([], _flags, cx) do
    case Terminal.secret(cx.terminal, "The new password, not shown as you type: ") do
      nil ->
        {:error, "Give the password on stdin, or type it when asked."}

      password ->
        with {:ok, answer} <- Context.call(cx, "password.set", %{"password" => password}),
             do: Context.report_done(cx, answer, "Set the admin's password.")
    end
  end

  defp revoke([id], _flags, cx) do
    with {:ok, answer} <- Context.call(cx, "tokens.revoke", %{"id" => id}),
         do: Context.report_done(cx, answer, "Revoked #{id}.")
  end
end
