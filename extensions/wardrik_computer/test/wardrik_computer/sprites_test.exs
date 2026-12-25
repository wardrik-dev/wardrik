defmodule WardrikComputer.SpritesTest do
  use ExUnit.Case, async: true

  alias Wardrik.Context
  alias WardrikComputer.Command
  alias WardrikComputer.Computer
  alias WardrikComputer.Entry
  alias WardrikComputer.Output
  alias WardrikComputer.Service
  alias WardrikComputer.Sprites
  alias WardrikComputer.Template
  alias WardrikComputer.Unavailable

  setup context do
    name = Module.concat(__MODULE__, "T#{context.line}")
    template = Template.new!(:app, image: "node:24", setup: ["npm i"], network: ["github.com"])
    agent = Context.new(agent_id: "acme/builder")
    computer = Computer.new(agent, template, "fix")
    %{stub: name, opts: [token: "t0k", req_options: [plug: {Req.Test, name}]], computer: computer}
  end

  defp answer(context, respond) do
    test = self()

    Req.Test.stub(context.stub, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      conn = Plug.Conn.fetch_query_params(conn)
      path = String.replace(conn.request_path, ~r/prepared-[0-9a-f]{16}/, "prepared")
      path = String.replace(path, context.computer.id, "fix")
      send(test, {conn.method, path, body, conn})
      respond(conn, respond.(conn.method, path))
    end)
  end

  defp respond(conn, {status, events}) when is_list(events) do
    body = Enum.map_join(events, "\n", &JSON.encode!/1)

    conn
    |> Plug.Conn.put_resp_content_type("application/x-ndjson")
    |> Plug.Conn.send_resp(status, body)
  end

  defp respond(conn, {status, body}) do
    conn
    |> Plug.Conn.put_status(status)
    |> Req.Test.json(body)
  end

  defp respond(conn, :closed), do: Req.Test.transport_error(conn, :closed)

  defp requests(seen \\ []) do
    receive do
      {method, path, _body, _conn} -> requests([method <> " " <> path | seen])
    after
      0 -> Enum.reverse(seen)
    end
  end

  defp answer_in_turn(answers) do
    {:ok, agent} = Agent.start_link(fn -> answers end)
    fn -> Agent.get_and_update(agent, fn [answer | rest] -> {answer, rest} end) end
  end

  defp refuse(status, code), do: {status, %{error: %{code: code, message: "Refused."}}}
  defp accept_fork, do: {200, [%{type: "fork"}]}

  defp exec(status, stdout),
    do:
      {200,
       [%{type: "exec_status"}, %{type: "exec", exit_status: status, stdout: stdout, stderr: ""}]}

  defp none, do: {404, %{error: %{code: "not_found", message: "No such Sprite."}}}

  describe "without a token" do
    setup context do
      keys = fn answer -> {WardrikComputer.Test.Vault, %{"SPRITES_TOKEN" => answer}} end
      options = Keyword.delete(context.opts, :token)
      %{keys: keys, options: [principal: %Wardrik.Principal{id: "acme"}] ++ options}
    end

    test "each request asks the keys for it", context do
      answer(context, fn "GET", _path -> {200, %{status: "running"}} end)
      opts = [keys: context.keys.({:ok, "t1"})] ++ context.options
      assert Sprites.open(context.computer, opts) == :ok
      assert_received {"GET", _path, _body, conn}
      assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer t1"]
    end

    test "says so where there's none, and lists no computers", context do
      opts = [keys: context.keys.({:error, :not_found})] ++ context.options
      command = %Command{argv: ["true"], timeout: 1}
      assert {:error, "Computers can't run" <> _rest} = Sprites.open(context.computer, opts)
      assert {:error, _message} = Sprites.run("fix", command, opts)
      assert {:error, _message} = Sprites.delete("fix", opts)
      assert Sprites.list(opts) == {:ok, []}
      assert requests() == []
    end

    test "says why keys that can't be read give none", context do
      opts = [keys: context.keys.({:error, :no_key})] ++ context.options
      assert {:error, "SPRITES_TOKEN can't be read: " <> _why} = Sprites.list(opts)
    end
  end

  describe "open" do
    test "prepares the template when there's none, then forks it", context do
      fork = answer_in_turn([none(), accept_fork()])

      answer(context, fn
        "GET", _path -> none()
        "POST", "/v1/sprites" -> {201, %{name: "x"}}
        "POST", "/v1/sprites/wardrik-prepared/exec" -> exec(0, "finished 0\ndone\n")
        "POST", "/v1/sprites/wardrik-prepared/policy/network" -> {200, %{rules: []}}
        "POST", "/v1/sprites/wardrik-prepared/checkpoint" -> {200, [%{type: "complete"}]}
        "POST", "/v1/sprites/wardrik-prepared/fork" -> fork.()
      end)

      assert Sprites.open(context.computer, context.opts) == :ok

      assert requests() == [
               "GET /v1/sprites/wardrik-fix",
               "POST /v1/sprites/wardrik-prepared/fork",
               "POST /v1/sprites",
               "POST /v1/sprites/wardrik-prepared/exec",
               "POST /v1/sprites/wardrik-prepared/exec",
               "POST /v1/sprites/wardrik-prepared/policy/network",
               "POST /v1/sprites/wardrik-prepared/checkpoint",
               "POST /v1/sprites/wardrik-prepared/fork"
             ]
    end

    test "sends the template's image, size, network and the token", context do
      fork = answer_in_turn([refuse(404, "checkpoint_not_found"), accept_fork()])

      answer(context, fn
        "GET", _path -> none()
        "POST", "/v1/sprites" -> {201, %{}}
        "POST", "/v1/sprites/wardrik-prepared/exec" -> exec(0, "finished 0\n")
        "POST", "/v1/sprites/wardrik-prepared/fork" -> fork.()
        "POST", _path -> {200, [%{type: "complete"}]}
      end)

      assert Sprites.open(context.computer, context.opts) == :ok

      assert_received {"POST", "/v1/sprites", body, conn}
      assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer t0k"]
      assert Plug.Conn.get_req_header(conn, "sprites-api-version") == ["2026-12-01"]

      assert %{
               "config" => %{"image_url" => "node:24", "max_cpus" => 2, "max_ram_gb" => 4}
             } = JSON.decode!(body)

      assert_received {"POST", "/v1/sprites/wardrik-prepared/policy/network", body, _conn}

      assert JSON.decode!(body) == %{
               "rules" => [
                 %{"domain" => "github.com", "action" => "allow"},
                 %{"domain" => "*.docker.io", "action" => "allow"},
                 %{"domain" => "production.cloudflare.docker.com", "action" => "allow"}
               ]
             }

      assert_received {"POST", "/v1/sprites/wardrik-prepared/fork", body, _conn}
      name = "wardrik-" <> context.computer.id
      assert JSON.decode!(body) == %{"id" => "ready", "new_sprite_name" => name}
    end

    test "logs in to an image's registry, and lets the computer reach its hosts", context do
      fork = answer_in_turn([refuse(404, "checkpoint_not_found"), accept_fork()])

      answer(context, fn
        "GET", _path -> none()
        "POST", "/v1/sprites" -> {201, %{}}
        "POST", "/v1/sprites/wardrik-prepared/exec" -> exec(0, "finished 0\n")
        "POST", "/v1/sprites/wardrik-prepared/fork" -> fork.()
        "POST", _path -> {200, [%{type: "complete"}]}
      end)

      template = %{context.computer.template | image: "ghcr.io/acme/app:1"}
      computer = %{context.computer | template: template}
      vault = {WardrikComputer.Test.Vault, %{"GHCR_LOGIN" => {:ok, "bot:s3cret"}}}

      opts =
        context.opts ++
          [
            registries: %{"ghcr.io" => "GHCR_LOGIN"},
            keys: vault,
            principal: %Wardrik.Principal{id: "acme"}
          ]

      assert Sprites.open(computer, opts) == :ok

      assert_received {"POST", "/v1/sprites", body, _conn}
      assert %{"config" => %{"image_auth" => auth}} = JSON.decode!(body)
      assert Base.decode64!(auth) == "bot:s3cret"

      assert_received {"POST", "/v1/sprites/wardrik-prepared/policy/network", body, _conn}
      domains = for rule <- JSON.decode!(body)["rules"], do: rule["domain"]
      assert domains == ["github.com", "ghcr.io", "pkg-containers.githubusercontent.com"]
    end

    test "sends no login for another registry, and lets the computer reach its host", context do
      fork = answer_in_turn([refuse(404, "checkpoint_not_found"), accept_fork()])

      answer(context, fn
        "GET", _path -> none()
        "POST", "/v1/sprites" -> {201, %{}}
        "POST", "/v1/sprites/wardrik-prepared/exec" -> exec(0, "finished 0\n")
        "POST", "/v1/sprites/wardrik-prepared/fork" -> fork.()
        "POST", _path -> {200, [%{type: "complete"}]}
      end)

      template = %{context.computer.template | image: "registry.acme.dev:5000/app:1"}
      computer = %{context.computer | template: template}
      opts = context.opts ++ [registries: %{"ghcr.io" => "GHCR_LOGIN"}]

      assert Sprites.open(computer, opts) == :ok

      assert_received {"POST", "/v1/sprites", body, _conn}
      refute Map.has_key?(JSON.decode!(body)["config"], "image_auth")

      assert_received {"POST", "/v1/sprites/wardrik-prepared/policy/network", body, _conn}
      domains = for rule <- JSON.decode!(body)["rules"], do: rule["domain"]
      assert domains == ["github.com", "registry.acme.dev:5000"]
    end

    test "says which image can't be pulled when its registry's login is missing", context do
      answer(context, fn
        "GET", _path -> none()
        "POST", _fork -> refuse(404, "checkpoint_not_found")
      end)

      vault = {WardrikComputer.Test.Vault, %{"HUB_LOGIN" => {:error, :not_found}}}

      opts =
        context.opts ++
          [
            registries: %{"docker.io" => "HUB_LOGIN"},
            keys: vault,
            principal: %Wardrik.Principal{id: "acme"}
          ]

      assert Sprites.open(context.computer, opts) ==
               {:error,
                "The image node:24 can't be pulled, because there's no HUB_LOGIN. " <>
                  "Ask a person to save one. It works at once."}

      refute "POST /v1/sprites" in requests()
    end

    test "does nothing for a computer that's there, and forks a prepared one", context do
      answer(context, fn "GET", _path -> {200, %{name: "x", status: "suspended"}} end)
      assert Sprites.open(context.computer, context.opts) == :ok
      assert requests() == ["GET /v1/sprites/wardrik-fix"]

      answer(context, fn
        "GET", "/v1/sprites/wardrik-fix" -> none()
        "POST", _fork -> accept_fork()
      end)

      assert Sprites.open(context.computer, context.opts) == :ok

      assert requests() == [
               "GET /v1/sprites/wardrik-fix",
               "POST /v1/sprites/wardrik-prepared/fork"
             ]
    end

    test "a template's secrets don't reach its preparation, or change which Sprite it uses",
         context do
      template = %{context.computer.template | secrets: %{"GH_TOKEN" => {:key, "GH_TOKEN"}}}

      answer(context, fn
        "GET", _path -> none()
        "POST", _fork -> accept_fork()
      end)

      [one, two] =
        for computer <- [context.computer, %{context.computer | template: template}] do
          assert Sprites.open(computer, context.opts) == :ok
          assert_received {"POST", _path, _body, conn}
          conn.request_path
        end

      assert one == two
    end

    test "waits for the computer another call is creating", context do
      for code <- ["already_exists", "idempotency_conflict"] do
        sprite = answer_in_turn([none(), {200, %{status: "running"}}])

        answer(context, fn
          "GET", _path -> sprite.()
          "POST", "/v1/sprites/wardrik-prepared/fork" -> refuse(409, code)
        end)

        assert Sprites.open(context.computer, context.opts) == :ok
        assert List.last(requests()) == "GET /v1/sprites/wardrik-fix"
      end
    end

    test "prepares a template along with another call, and sets its rules first", context do
      fork = answer_in_turn([none(), none(), accept_fork()])

      rules =
        answer_in_turn([
          {409, %{error: "network_policy_update_in_progress"}},
          {200, %{rules: []}}
        ])

      answer(context, fn
        "GET", "/v1/sprites/wardrik-prepared" ->
          {200, %{status: "running"}}

        "GET", _path ->
          none()

        "POST", "/v1/sprites" ->
          refuse(409, "already_exists")

        "POST", "/v1/sprites/wardrik-prepared/exec" ->
          exec(0, "finished 0\n")

        "POST", "/v1/sprites/wardrik-prepared/policy/network" ->
          rules.()

        "POST", "/v1/sprites/wardrik-prepared/checkpoint" ->
          refuse(409, "checkpoint_already_exists")

        "POST", "/v1/sprites/wardrik-prepared/fork" ->
          fork.()
      end)

      assert Sprites.open(context.computer, context.opts) == :ok

      assert Enum.take(requests(), -3) == [
               "POST /v1/sprites/wardrik-prepared/policy/network",
               "POST /v1/sprites/wardrik-prepared/checkpoint",
               "POST /v1/sprites/wardrik-prepared/fork"
             ]
    end

    test "waits while the Sprite of a preparation that failed is deleted", context do
      prepared = answer_in_turn([{200, %{status: "deleting"}}])
      fork = answer_in_turn([none(), none(), accept_fork()])
      created = answer_in_turn([refuse(409, "already_exists"), {201, %{}}])

      answer(context, fn
        "GET", "/v1/sprites/wardrik-prepared" -> prepared.()
        "GET", _path -> none()
        "POST", "/v1/sprites" -> created.()
        "POST", "/v1/sprites/wardrik-prepared/exec" -> exec(0, "finished 0\n")
        "POST", "/v1/sprites/wardrik-prepared/fork" -> fork.()
        "POST", _path -> {200, [%{type: "complete"}]}
      end)

      assert Sprites.open(context.computer, context.opts) == :ok
      assert Enum.count(requests(), &(&1 == "POST /v1/sprites")) == 2
    end

    test "a template open to every domain sets no rules", context do
      computer = context.computer
      computer = %{computer | template: %{computer.template | network: :open}}
      fork = answer_in_turn([none(), accept_fork()])

      answer(context, fn
        "GET", _path -> none()
        "POST", "/v1/sprites/wardrik-prepared/exec" -> exec(0, "finished 0\n")
        "POST", "/v1/sprites/wardrik-prepared/fork" -> fork.()
        "POST", _path -> {200, %{}}
      end)

      assert Sprites.open(computer, context.opts) == :ok
      refute "POST /v1/sprites/wardrik-prepared/policy/network" in requests()
    end

    test "a failed setup says why, and the next call starts over", context do
      for {text, said} <- [
            {"finished 1\nE404\n", "exited with status 1:\n\nE404"},
            {"lost\nhalf\n", "restarted while it ran"}
          ] do
        setup = answer_in_turn([exec(0, "finished 0\n"), exec(0, text)])

        answer(context, fn
          "GET", _path -> none()
          "POST", "/v1/sprites" -> {201, %{}}
          "POST", "/v1/sprites/wardrik-prepared/fork" -> none()
          "POST", "/v1/sprites/wardrik-prepared/exec" -> setup.()
          "DELETE", "/v1/sprites/wardrik-prepared" -> {204, %{}}
        end)

        assert {:error, message} = Sprites.open(context.computer, context.opts)
        assert message =~ "The template's setup failed at `npm i`."
        assert message =~ said
        assert List.last(requests()) == "DELETE /v1/sprites/wardrik-prepared"
      end
    end

    test "says what's wrong with the image, the token or the computer", context do
      answer(context, fn
        "GET", _path -> none()
        "POST", "/v1/sprites/wardrik-prepared/fork" -> none()
        "POST", _path -> {422, %{error: %{code: "image_not_found", message: "No such image."}}}
      end)

      assert Sprites.open(context.computer, context.opts) == {:error, "No such image."}

      answer(context, fn _method, _path -> {401, %{error: "Bad token."}} end)
      assert Sprites.open(context.computer, context.opts) == {:error, "Bad token."}

      answer(context, fn _method, _path -> {403, %{}} end)

      assert Sprites.open(context.computer, context.opts) ==
               {:error, "Sprites answered 403 without saying why."}

      answer(context, fn "GET", _path ->
        {200, %{name: "x", status: "error", last_error_message: "Disk full."}}
      end)

      assert {:error, "The computer failed: Disk full." <> _rest} =
               Sprites.open(context.computer, context.opts)
    end

    test "raises what a retry may fix", context do
      answer(context, fn "GET", _path -> {200, %{name: "x", status: "deleting"}} end)

      assert_raise Unavailable, ~r/created or deleted/, fn ->
        Sprites.open(context.computer, [wait: 1] ++ context.opts)
      end

      answer(context, fn
        "GET", "/v1/sprites/wardrik-fix" ->
          none()

        "POST", _fork ->
          {200, [%{type: "error", code: "fork_source_busy", error: "Busy."}]}
      end)

      assert_raise Unavailable, "Busy.", fn -> Sprites.open(context.computer, context.opts) end
    end
  end

  describe "run" do
    @command %Command{argv: ["echo", "hi"], timeout: 5_000, env: %{"A" => "b"}}

    test "returns the exit status and what it wrote", context do
      answer(context, fn "POST", "/v1/sprites/wardrik-pc/exec" ->
        {200, [%{type: "exec", exit_status: 3, stdout: "out", stderr: "err"}]}
      end)

      assert Sprites.run("pc", @command, context.opts) ==
               {:ok, %Output{status: 3, text: "outerr"}}

      assert_received {"POST", _path, body, _conn}

      assert %{"argv" => ["echo", "hi"], "env" => %{"A" => "b"}, "timeout_ms" => 5000} =
               JSON.decode!(body)
    end

    test "sends an argument over 8 KB in pieces that the computer joins", context do
      answer(context, fn _method, _path -> exec(0, "") end)
      long = String.duplicate("é", 9_000) <> "$HOME \"'\n"
      command = %{@command | argv: ["printf", "%s|", long, "", "a b"]}

      assert {:ok, _output} = Sprites.run("pc", command, context.opts)

      assert_received {"POST", _path, body, _conn}
      %{"argv" => [program | arguments] = argv} = JSON.decode!(body)
      assert Enum.all?(argv, &(byte_size(&1) <= 8_192))
      assert System.cmd(program, arguments) == {"#{long}||a b|", 0}
    end

    test "refuses an argument that's too long for Linux", context do
      command = %{@command | argv: ["echo", String.duplicate("a", 131_072)]}

      assert {:error, "The command is over 128 KB." <> _rest} =
               Sprites.run("pc", command, context.opts)
    end

    test "returns what Sprites says went wrong", context do
      answer(context, fn _method, _path ->
        {200, [%{type: "error", error: %{code: "exec_timeout", message: "Timed out."}}]}
      end)

      assert Sprites.run("pc", @command, context.opts) == {:error, "Timed out."}
    end

    test "raises when Sprites is busy, fails, drops or ends early", context do
      for {response, said} <- [
            {{429, %{error: "Slow down."}}, "Sprites answered 429: Slow down."},
            {{503, [%{error: %{code: "busy", message: "Later."}}]},
             "Sprites answered 503: Later."},
            {:closed, "Sprites didn't answer: socket closed"},
            {{200, [%{type: "exec_status"}]}, "Sprites ended the command's answer early."}
          ] do
        answer(context, fn _method, _path -> response end)
        assert_raise Unavailable, said, fn -> Sprites.run("pc", @command, context.opts) end
      end

      Req.Test.stub(context.stub, &Plug.Conn.send_resp(&1, 200, ~s({"type":"exec_st)))

      assert_raise Unavailable, "Sprites ended its answer early.", fn ->
        Sprites.run("pc", @command, context.opts)
      end
    end
  end

  test "writes a file's bytes", context do
    answer(context, fn "PUT", "/v1/sprites/wardrik-pc/fs/write" -> {200, %{size: 2}} end)
    file = %WardrikComputer.File{path: "/w/a b", content: <<0, 255>>}
    assert Sprites.write("pc", file, context.opts) == :ok
    assert_received {"PUT", _path, <<0, 255>>, conn}
    assert conn.query_params == %{"path" => "/w/a b"}
    assert Plug.Conn.get_req_header(conn, "content-type") == ["application/octet-stream"]
  end

  test "serves an app, and returns its URL", context do
    service = %Service{name: "app", argv: ["npm", "start"], directory: "/w", port: 3000}

    answer(context, fn
      "PUT", "/v1/sprites/wardrik-pc/services/app" ->
        {200, [%{type: "sprite"}]}

      "GET", "/v1/sprites/wardrik-pc/services/app" ->
        {200, %{data: %{public_url: "https://app.test"}}}
    end)

    assert Sprites.serve("pc", service, context.opts) == {:ok, "https://app.test"}
    assert_received {"PUT", _path, body, _conn}

    assert JSON.decode!(body) == %{
             "endpoint" => %{"port" => 3000, "protocol" => "http"},
             "process" => %{"argv" => ["npm", "start"], "cwd" => "/w"},
             "restart" => "always"
           }

    answer(context, fn _method, _path -> {200, %{type: "sprite"}} end)
    assert Sprites.serve("pc", service, context.opts) == {:error, "Sprites gave no URL for app."}

    answer(context, fn "PUT", _path -> {400, %{error: "Bad name."}} end)
    assert Sprites.serve("pc", service, context.opts) == {:error, "Bad name."}
  end

  test "deletes a computer, there or not", context do
    for {response, result} <- [
          {{204, %{}}, :ok},
          {none(), :ok},
          {{403, %{error: "Not yours."}}, {:error, "Not yours."}}
        ] do
      answer(context, fn "DELETE", "/v1/sprites/wardrik-pc" -> response end)
      assert Sprites.delete("pc", context.opts) == result
    end
  end

  test "lists every page, with when each computer was last used", context do
    Req.Test.stub(context.stub, fn conn ->
      conn = Plug.Conn.fetch_query_params(conn)
      assert %{"prefix" => "dev-"} = conn.query_params

      case conn.query_params do
        %{"continuation_token" => "two"} ->
          Req.Test.json(conn, %{
            sprites: [%{name: "dev-c", status: "running"}],
            has_more: false
          })

        _first ->
          Req.Test.json(conn, %{
            sprites: [
              %{name: "dev-a", status: "cold", last_running_at: "2026-12-01T00:00:00Z"},
              %{
                name: "dev-b",
                status: "cold",
                last_running_at: nil,
                created_at: "2026-12-02T00:00:00Z"
              }
            ],
            has_more: true,
            next_continuation_token: "two"
          })
      end
    end)

    assert {:ok, [a, b, c]} = Sprites.list([prefix: "dev"] ++ context.opts)
    assert a == %Entry{id: "a", used_at: ~U[2026-12-01 00:00:00Z]}
    assert b == %Entry{id: "b", used_at: ~U[2026-12-02 00:00:00Z]}
    assert c.id == "c"
    assert DateTime.diff(DateTime.utc_now(), c.used_at) < 60

    answer(context, fn _method, _path -> {401, %{error: "Bad token."}} end)
    assert Sprites.list(context.opts) == {:error, "Bad token."}
  end
end
