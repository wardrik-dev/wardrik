defmodule WardrikDaemon.PasswordTest do
  use ExUnit.Case, async: true

  import WardrikDaemon.Test

  alias WardrikDaemon.Client
  alias WardrikDaemon.Password
  alias WardrikDaemon.Tokens

  defp store(context) do
    store = Wardrik.Store.ETS.new(name: :"passwords #{context.test}")
    start_supervised!({Wardrik.Store, store})
    Wardrik.Store.scope(store, "wardrik_daemon")
  end

  defp start(context, env) do
    context = dirs(context)
    port = free_port()

    write(context, "config.yaml", """
    http: {port: #{port}}
    web: {enabled: false}
    defaults: {model: #{model()}}
    """)

    context = start_daemon(update_in(context.env, &Map.merge(&1, env)))
    Map.put(context, :url, "http://127.0.0.1:#{port}")
  end

  defp list(context, secret),
    do: Client.run(%Client{url: context.url, secret: secret}, "agents.list", %{})

  test "sets only the first password, and changes it in place", context do
    store = store(context)
    refute Password.valid?(store, "first")

    assert Password.set_first(store, "first") == :ok
    assert Password.set_first(store, "second") == :ok
    assert Password.valid?(store, "first")
    refute Password.valid?(store, "second")

    assert Password.set(store, "third") == :ok
    assert Password.valid?(store, "third")
    refute Password.valid?(store, "first")
    assert {:error, _why} = Password.set(store, "wdk_like_a_token")
  end

  test "keeps no password in the store", context do
    store = store(context)
    :ok = Password.set_first(store, "correct horse")
    passwords = Wardrik.Store.scope(store, "passwords")
    assert [{"admin", kept, _vsn}] = Wardrik.Store.entries(passwords)
    refute inspect(kept) =~ "correct horse"
  end

  test "reads the password from a variable or a file", context do
    %{root: root} = dirs(context)
    File.mkdir_p!(root)
    path = Path.join(root, "password")
    File.write!(path, "from a file\n")

    assert Password.read_env(%{}) == {:ok, []}
    assert Password.read_env(%{"WARDRIK_PASSWORD" => ""}) == {:ok, []}
    assert Password.read_env(%{"WARDRIK_PASSWORD" => "typed"}) == {:ok, ["typed"]}
    assert Password.read_env(%{"WARDRIK_PASSWORD_FILE" => path}) == {:ok, ["from a file"]}

    for env <- [
          %{"WARDRIK_PASSWORD" => "typed", "WARDRIK_PASSWORD_FILE" => path},
          %{"WARDRIK_PASSWORD_FILE" => path <> " missing"},
          %{"WARDRIK_PASSWORD" => "wdk_like_a_token"}
        ] do
      assert {:error, why} = Password.read_env(env)
      assert why =~ "WARDRIK_PASSWORD"
    end
  end

  test "lets an app connect with the password alone, as the admin", context do
    context = start(context, %{"WARDRIK_PASSWORD" => "correct horse"})

    assert {:ok, %{"agents" => []}} = list(context, "correct horse")
    assert {:error, "unauthorized", _message} = list(context, "wrong")

    basic = Req.get!(context.url <> "/v1/agents", auth: {:basic, "admin:correct horse"})
    assert basic.status == 200

    agent = %{"owner" => "default", "name" => "support", "model" => model()}
    admin = %Client{url: context.url, secret: "correct horse"}
    assert {:ok, %{"id" => _id}} = Client.run(admin, "agents.create", agent)
  end

  test "only the admin changes the password", context do
    context = start(context, %{"WARDRIK_PASSWORD" => "first"})

    {:ok, %{secret: secret}} =
      Tokens.create(context.daemon_store,
        name: "ana",
        subject: "user:default/@ana",
        expires: DateTime.add(DateTime.utc_now(), 1, :hour)
      )

    ana = %Client{url: context.url, secret: secret}
    assert {:error, "forbidden", _why} = Client.run(ana, "password.set", %{"password" => "mine"})

    admin = %Client{url: context.url, secret: "first"}
    assert {:ok, nil} = Client.run(admin, "password.set", %{"password" => "second"})
    assert {:error, "unauthorized", _message} = list(context, "first")
    assert {:ok, _agents} = list(context, "second")
  end

  test "says when it runs and when it's ready, without a token", context do
    context = start(context, %{})

    assert %{status: 200, body: %{"status" => "ok"}} = Req.get!(context.url <> "/health")
    assert %{status: 200, body: %{"status" => "ready"}} = Req.get!(context.url <> "/ready")
  end

  test "serves its icon without a token", context do
    context = start(context, %{})
    icon = Req.get!(context.url <> "/favicon.ico")

    assert %{status: 200, body: <<0, 0, 1, 0, _rest::binary>>} = icon
    assert ["image/x-icon"] = Req.Response.get_header(icon, "content-type")
  end
end
