{:ok, _registry} = Supervisor.start_link([WardrikComputer.Test.Kube], strategy: :one_for_one)
ExUnit.start(assert_receive_timeout: 5_000)
