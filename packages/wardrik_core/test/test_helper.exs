# reach.check runs earlier in the same VM during precommit, and sets the logger back to debug.
Logger.configure(level: :warning)

Mimic.copy(ReqLLM)
Mimic.copy(ReqLLM.StreamResponse)
Mimic.copy(DurableServer.Supervisor)
Mimic.copy(DurableServer)

{:ok, _} =
  Supervisor.start_link(
    [
      {WardrikCore.Backends.MemoryStore, name: :wardrik_core_test},
      {WardrikCore,
       prefix: "test/", backend: {WardrikCore.Backends.MemoryStore, name: :wardrik_core_test}}
    ],
    strategy: :rest_for_one
  )

ExUnit.start(assert_receive_timeout: 5_000)
