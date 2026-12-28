defmodule WardrikDaemon.AgentLimitTest do
  use ExUnit.Case, async: true

  import WardrikDaemon.Test

  alias WardrikDaemon.Client
  alias WardrikDaemon.Tokens

  setup context do
    context = fake_model(dirs(context))
    port = free_port()

    write(context, "config.yaml", """
    org: payments
    http: {port: #{port}}
    web: {enabled: false}
    #{context.models}
    defaults: {model: #{model()}}
    agents: {max: 2}
    """)

    write(context, "agents/triage.md", "---\ndescription: Triages.\n---\nYou triage.\n")
    context = start_daemon(context)
    Map.put(context, :url, "http://127.0.0.1:#{port}")
  end

  defp admin(context) do
    {:ok, %{secret: secret}} =
      Tokens.create(context.daemon_store,
        name: "test",
        subject: "user:admin",
        expires: DateTime.add(DateTime.utc_now(), 1, :hour)
      )

    %Client{url: context.url, secret: secret}
  end

  test "refuses to make an agent beyond agents.max, and keeps no record of it", context do
    admin = admin(context)
    made = %{"owner" => "payments", "model" => model()}

    assert {:ok, _notes} = Client.run(admin, "agents.create", Map.put(made, "name", "notes"))

    assert {:error, "forbidden", message} =
             Client.run(admin, "agents.create", Map.put(made, "name", "writer"))

    assert message =~ "agents.max is 2"

    assert {:ok, %{"agents" => []}} =
             Client.run(admin, "agents.find", %{"owner" => "payments", "name" => "writer"})
  end

  test "loads no agent file beyond agents.max", context do
    admin = admin(context)
    write(context, "agents/notes.md", "---\ndescription: Notes.\n---\nYou take notes.\n")
    write(context, "agents/writer.md", "---\ndescription: Writes.\n---\nYou write.\n")

    assert {:ok, %{"problems" => [_problem]}} = Client.run(admin, "deployment.reload", %{})

    found =
      for name <- ["triage", "notes", "writer"],
          {:ok, %{"agents" => [_agent]}} <-
            [Client.run(admin, "agents.find", %{"owner" => "payments", "name" => name})],
          do: name

    assert [_first, _second] = found
  end
end
