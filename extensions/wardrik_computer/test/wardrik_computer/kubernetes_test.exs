defmodule WardrikComputer.KubernetesTest do
  use ExUnit.Case, async: true

  alias WardrikComputer.Command
  alias WardrikComputer.Computer
  alias WardrikComputer.Entry
  alias WardrikComputer.File
  alias WardrikComputer.Kubernetes
  alias WardrikComputer.Output
  alias WardrikComputer.Service
  alias WardrikComputer.Template
  alias WardrikComputer.Test.Kube
  alias WardrikComputer.Unavailable

  @pod "/api/v1/namespaces/default/pods/wardrik-fix"
  @exec @pod <> "/exec"
  @success ~s({"status":"Success"})

  setup do
    template = Template.new!(:app, image: "node:24", setup: ["npm i"], cpus: 1, memory_gb: 2)
    opts = [pull_secrets: ["ghcr-login"], wait: 3_000] ++ Kube.options()
    %{opts: opts, computer: %Computer{id: "fix", template: template}}
  end

  defp answer(respond) do
    test = self()

    Kube.answer(fn request ->
      send(test, request)
      respond.(request)
    end)
  end

  defp exit_with(code),
    do:
      {:error,
       ~s({"status":"Failure","details":{"causes":[{"reason":"ExitCode","message":"#{code}"}]}})}

  defp running(labels \\ %{}) do
    %{
      "metadata" => %{
        "name" => "wardrik-fix",
        "labels" => labels,
        "annotations" => %{"computer-used-at" => DateTime.to_iso8601(DateTime.utc_now())}
      },
      "status" => %{
        "phase" => "Running",
        "podIP" => "10.0.0.7",
        "containerStatuses" => [%{"state" => %{"running" => %{}}}]
      }
    }
  end

  defp read_input(input) do
    [_size, encoded] = String.split(input, "\n", parts: 2)
    Base.decode64!(encoded)
  end

  describe "open/2" do
    test "creates a pod for the computer, runs the setup in it, then marks it ready", context do
      {:ok, created} = Agent.start_link(fn -> false end)

      answer(fn
        {:get, @pod, nil} ->
          if Agent.get(created, & &1), do: {:ok, running()}, else: {:error, "NotFound"}

        {:post, "/api/v1/namespaces/default/pods", pod} ->
          Agent.update(created, fn _created -> true end)
          {:ok, pod}

        {:exec, @exec, _argv, _input} ->
          [{:stdout, "finished 0\nadded 1 package\n"}, {:error, @success}]

        {:patch, @pod, _change} ->
          {:ok, running(%{"computer-ready" => "true"})}
      end)

      assert Kubernetes.open(context.computer, context.opts) == :ok

      assert_received {:post, _path, pod}
      assert pod["metadata"]["labels"] == %{"computer-prefix" => "wardrik"}
      assert pod["spec"]["automountServiceAccountToken"] == false
      assert pod["spec"]["restartPolicy"] == "Never"
      assert pod["spec"]["imagePullSecrets"] == [%{"name" => "ghcr-login"}]
      [container] = pod["spec"]["containers"]
      assert container["image"] == "node:24"
      assert container["resources"]["limits"] == %{"cpu" => "1", "memory" => "2Gi"}

      assert_received {:exec, @exec, ["sh", "-c", _script, "input-run", "sh", "-c", job | _], _}
      assert job =~ "summary: Start a job"

      assert_received {:patch, @pod,
                       %{"metadata" => %{"labels" => %{"computer-ready" => "true"}}}}
    end

    test "only looks at a ready pod that was used lately", context do
      answer(fn {:get, @pod, nil} -> {:ok, running(%{"computer-ready" => "true"})} end)

      assert Kubernetes.open(context.computer, context.opts) == :ok
      refute_received {:patch, _path, _change}
    end

    test "notes the time on a ready pod not used for an hour", context do
      ready = running(%{"computer-ready" => "true"})
      old = put_in(ready, ["metadata", "annotations", "computer-used-at"], "2026-01-01T00:00:00Z")

      answer(fn
        {:get, @pod, nil} -> {:ok, old}
        {:patch, @pod, change} -> {:ok, change}
      end)

      assert Kubernetes.open(context.computer, context.opts) == :ok

      assert_received {:patch, @pod,
                       %{"metadata" => %{"annotations" => %{"computer-used-at" => _}}}}
    end

    test "says to delete a computer whose container stopped", context do
      stopped = %{
        "metadata" => %{"name" => "wardrik-fix"},
        "status" => %{
          "phase" => "Failed",
          "containerStatuses" => [
            %{"state" => %{"terminated" => %{"reason" => "OOMKilled", "exitCode" => 137}}}
          ]
        }
      }

      answer(fn {:get, @pod, nil} -> {:ok, stopped} end)

      assert {:error, message} = Kubernetes.open(context.computer, context.opts)
      assert message =~ "OOMKilled, with exit code 137"
      assert message =~ "Delete it"
    end

    test "deletes a pod whose image can't be pulled", context do
      pending = %{
        "metadata" => %{"name" => "wardrik-fix"},
        "status" => %{
          "phase" => "Pending",
          "containerStatuses" => [
            %{"state" => %{"waiting" => %{"reason" => "ErrImagePull", "message" => "denied"}}}
          ]
        }
      }

      answer(fn
        {:get, @pod, nil} -> {:ok, pending}
        {:delete, @pod, _body} -> {:ok, pending}
      end)

      assert {:error, message} = Kubernetes.open(context.computer, context.opts)
      assert message =~ "node:24 can't be pulled (denied)"
      assert_received {:delete, @pod, _body}
    end

    test "deletes the pod and says which line failed when the setup fails", context do
      answer(fn
        {:get, @pod, nil} ->
          {:ok, running()}

        {:exec, @exec, argv, _input} ->
          if "setup-1" in argv,
            do: [{:stdout, "finished 1\nno package.json\n"}, {:error, @success}],
            else: [{:stdout, "finished 0\n"}, {:error, @success}]

        {:delete, @pod, _body} ->
          {:ok, running()}
      end)

      assert {:error, message} = Kubernetes.open(context.computer, context.opts)
      assert message =~ "The template's setup failed at `npm i`. It exited with status 1"
      assert_received {:delete, @pod, _body}
    end

    test "gives up on a pod that is still starting after the wait", context do
      pending = %{"metadata" => %{"name" => "wardrik-fix"}, "status" => %{"phase" => "Pending"}}
      answer(fn {:get, @pod, nil} -> {:ok, pending} end)

      assert_raise Unavailable, ~r/still starting \(it's Pending\)/, fn ->
        Kubernetes.open(context.computer, Keyword.put(context.opts, :wait, 1_000))
      end
    end

    test "refuses a template with network rules", context do
      template = Template.new!(:app, image: "node:24", network: ["github.com"])
      computer = %{context.computer | template: template}

      assert {:error, message} = Kubernetes.open(computer, context.opts)
      assert message =~ "can't limit a pod to domains"
    end

    test "raises when the API can't be reached", context do
      answer(fn {:get, @pod, nil} -> {:error, %K8s.Client.HTTPError{message: "refused"}} end)

      assert_raise Unavailable, ~r/can't be reached: refused/, fn ->
        Kubernetes.open(context.computer, context.opts)
      end
    end
  end

  describe "run/3" do
    test "sends the environment on standard input and returns the exit status", context do
      answer(fn {:exec, @exec, _argv, _input} ->
        [{:stdout, "out\n"}, {:stderr, "err\n"}, exit_with(3)]
      end)

      command = %Command{argv: ["make"], timeout: 1_000, env: %{"TOKEN" => "it's"}}

      assert Kubernetes.run("fix", command, context.opts) ==
               {:ok, %Output{status: 3, text: "out\nerr\n"}}

      assert_received {:exec, @exec, argv, input}
      assert List.last(argv) == "make"
      refute Enum.any?(argv, &(&1 =~ "it's"))
      assert read_input(input) == "export TOKEN='it'\\''s'\n"
    end

    test "returns a command that succeeded with status 0", context do
      answer(fn {:exec, @exec, _argv, _input} -> [{:stdout, "ok"}, {:error, @success}] end)
      command = %Command{argv: ["true"], timeout: 1_000}

      assert Kubernetes.run("fix", command, context.opts) == {:ok, %Output{status: 0, text: "ok"}}
    end

    test "returns the cluster's reason when the command can't run", context do
      answer(fn {:exec, @exec, _argv, _input} ->
        [{:error, ~s({"status":"Failure","message":"container not found"})}]
      end)

      command = %Command{argv: ["true"], timeout: 1_000}
      assert Kubernetes.run("fix", command, context.opts) == {:error, "container not found"}
    end

    test "raises when the answer ends without a status", context do
      answer(fn {:exec, @exec, _argv, _input} -> [{:stdout, "partial"}] end)

      assert_raise Unavailable, ~r/ended the command's answer early/, fn ->
        Kubernetes.run("fix", %Command{argv: ["true"], timeout: 1_000}, context.opts)
      end
    end
  end

  describe "write/3" do
    test "sends the content on standard input", context do
      answer(fn {:exec, @exec, _argv, _input} -> [{:error, @success}] end)
      file = %File{path: "/workspace/a.bin", content: <<0, 255>>}

      assert Kubernetes.write("fix", file, context.opts) == :ok
      assert_received {:exec, @exec, argv, input}
      assert List.last(argv) == "/workspace/a.bin"
      assert read_input(input) == <<0, 255>>
    end

    test "says why a file can't be written", context do
      answer(fn {:exec, @exec, _argv, _input} ->
        [{:stdout, "Read-only file system\n"}, exit_with(1)]
      end)

      file = %File{path: "/a", content: "x"}

      assert Kubernetes.write("fix", file, context.opts) ==
               {:error, "/a can't be written: Read-only file system"}
    end
  end

  test "serve/3 starts the app and returns the pod's address", context do
    answer(fn
      {:get, @pod, nil} -> {:ok, running()}
      {:exec, @exec, _argv, _input} -> [{:error, @success}]
    end)

    service = %Service{name: "web", argv: ["npm", "start"], directory: "/workspace", port: 3000}
    assert Kubernetes.serve("fix", service, context.opts) == {:ok, "http://10.0.0.7:3000"}
    assert_received {:exec, @exec, argv, _input}
    assert Enum.take(argv, -4) == ["web", "/workspace", "npm", "start"]
  end

  test "delete/2 deletes the pod, and succeeds when there is none", context do
    answer(fn {:delete, @pod, _body} -> {:error, "NotFound"} end)
    assert Kubernetes.delete("fix", context.opts) == :ok
  end

  test "list/1 returns the pods with the prefix and when each was used", context do
    pod = %{
      "metadata" => %{
        "name" => "wardrik-fix",
        "creationTimestamp" => "2026-12-01T00:00:00Z",
        "annotations" => %{"computer-used-at" => "2026-12-02T00:00:00Z"}
      }
    }

    fresh = %{
      "metadata" => %{"name" => "wardrik-new", "creationTimestamp" => "2026-12-03T00:00:00Z"}
    }

    answer(fn {:get, "/api/v1/namespaces/default/pods", nil} ->
      {:ok, %{"items" => [pod, fresh]}}
    end)

    assert Kubernetes.list(context.opts) ==
             {:ok,
              [
                %Entry{id: "fix", used_at: ~U[2026-12-02 00:00:00Z]},
                %Entry{id: "new", used_at: ~U[2026-12-03 00:00:00Z]}
              ]}
  end

  test "says why computers can't run without a kubeconfig outside a cluster", context do
    opts = Keyword.drop(context.opts, [:kubeconfig])
    assert {:error, message} = Kubernetes.list(opts)
    assert message =~ "doesn't run in a Kubernetes pod"
  end

  test "base_template/0 gives a valid template" do
    assert %Template{directory: "/workspace"} = Template.new!(:linux, Kubernetes.base_template())
  end
end
