# reach.check runs earlier in the same VM during precommit, and sets the logger back to debug.
Logger.configure(level: :warning)

{:ok, _server} = WardrikWeb.Test.Server.start()
{:ok, _servers} = WardrikWeb.Test.Servers.start()
{:ok, _connections} = WardrikWeb.Test.Connections.start()

{:ok, _pubsub} =
  Supervisor.start_link([{Phoenix.PubSub, name: WardrikWeb.Test.PubSub}], strategy: :one_for_one)

{:ok, _endpoint} =
  WardrikWeb.Test.Endpoint.start_link(
    secret_key_base: String.duplicate("k", 64),
    live_view: [signing_salt: "test-live-salt"],
    pubsub_server: WardrikWeb.Test.PubSub,
    server: false
  )

ExUnit.start(assert_receive_timeout: 5_000)
