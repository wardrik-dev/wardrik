defmodule WardrikComputer.SecretsTest do
  use ExUnit.Case, async: true

  alias Wardrik.Context
  alias Wardrik.Credentials.Authorization
  alias Wardrik.Credentials.Endpoint
  alias Wardrik.Tool
  alias Wardrik.ToolCall
  alias WardrikComputer.Computer
  alias WardrikComputer.Template
  alias WardrikComputer.Test.Local
  alias WardrikComputer.Test.Vault

  @moduletag :tmp_dir

  setup %{tmp_dir: root} = context do
    name = Module.concat(__MODULE__, "T#{context.line}")

    secrets = %{"GH_TOKEN" => {:credential, "github"}, "NPM_TOKEN" => {:key, "NPM"}}
    directory = Path.join(root, "work")

    start_supervised!(
      {WardrikComputer,
       name: name,
       adapter: {Local, root: root, test: self()},
       sweep: :infinity,
       templates: [app: [image: "node:24", directory: directory, secrets: secrets]]}
    )

    %{directory: directory, tools: WardrikComputer.tools(nil, name: name, template: :app)}
  end

  defp call(context, name, args, answers) do
    call = %ToolCall{id: "call_1", name: name, arguments: Map.put(args, "work", "fix")}
    vault = Map.merge(%{"github" => {:ok, "ghs_1"}, "NPM" => {:ok, "npm_1"}}, answers)

    turn =
      Context.new(
        agent_id: "acme/builder",
        principal: "acme/@maria",
        credentials: {Vault, vault},
        keys: {Vault, vault},
        step: {:tool_call, call}
      )

    Tool.call(context.tools, call, turn)
  end

  defp run(context, command, answers \\ %{}),
    do: call(context, "computer_run", %{"command" => command}, answers)

  test "a command gets each secret, and what it prints hides them", context do
    command = "echo ${#GH_TOKEN} $GH_TOKEN $NPM_TOKEN"

    assert run(context, command) ==
             {:ok, %{"status" => 0, "output" => "5 [GH_TOKEN] [NPM_TOKEN]\n"}}

    assert_received {:ran, command}
    assert command.env == %{"GH_TOKEN" => "ghs_1", "NPM_TOKEN" => "npm_1"}
    refute Enum.any?(command.argv, &(&1 =~ "ghs_1"))
  end

  test "a key that names where it comes from isn't looked up in the agent's keys", context do
    computers = Module.concat(__MODULE__, "T#{context.line}")
    given = {Vault, %{"NPM" => {:ok, "npm_given"}}}
    secrets = %{"NPM_TOKEN" => {:key, "NPM", given}, "GONE" => {:key, "GONE", given}}

    tools = fn secrets ->
      options = [image: "node:24", directory: context.directory, secrets: secrets]
      template = Template.new!("saved", options)
      WardrikComputer.build_tools(computers, template)
    end

    npm = Map.take(secrets, ["NPM_TOKEN"])
    given_only = %{context | tools: tools.(npm)}
    assert {:ok, %{"status" => 0}} = run(given_only, "true")
    assert_received {:ran, %{env: %{"NPM_TOKEN" => "npm_given"}}}

    missing = {:error, :not_found}
    gone = {Vault, %{"GONE" => missing}}
    unset = %{context | tools: tools.(%{"GONE" => {:key, "GONE", gone}})}

    assert run(unset, "true", %{"GONE" => {:ok, "the agent's own"}}) ==
             {:error, "The command needs GONE, and no key named GONE is set."}
  end

  test "a command that needs a sign-in waits for it, and no computer starts", context do
    assert {:park, %Authorization{}} =
             run(context, "true", %{"github" => {:authorize, "https://sign.in"}})

    refute_received {:ran, _command}
  end

  test "says which secret is missing", context do
    assert run(context, "true", %{"NPM" => {:error, :not_found}}) ==
             {:error, "The command needs NPM_TOKEN, and no key named NPM is set."}

    assert run(context, "true", %{"github" => {:error, "No such account."}}) ==
             {:error, "The command needs GH_TOKEN, which can't be fetched: No such account."}

    assert run(context, "true", %{"github" => {:ok, %Endpoint{url: "https://mcp.test"}}}) ==
             {:error, "GH_TOKEN has no token to give the command."}
  end

  test "an app that's served gets no secret", context do
    assert {:ok, _url} =
             call(context, "computer_serve", %{"command" => "npm start", "port" => 3000}, %{})

    assert_received {:served, _id, service}
    refute Map.has_key?(service, :env)
  end

  test "changing the secrets keeps an agent's computer" do
    agent = Context.new(agent_id: "acme/builder")
    ids = for secrets <- [%{}, %{"A" => {:key, "B"}}], do: name_computer(agent, secrets)
    assert [id, id] = ids
  end

  defp name_computer(agent, secrets) do
    template = Template.new!(:app, image: "node:24", secrets: secrets)
    Computer.new(agent, template, "fix").id
  end
end
