defmodule WardrikComputer.Kubernetes do
  @options NimbleOptions.new!(
             kubeconfig: [
               type: :string,
               doc:
                 "The path of a kubeconfig file. Without it, computers run in the cluster that the daemon runs in, with the pod's service account."
             ],
             context: [
               type: :string,
               doc: "The kubeconfig's context to use. Its current context unless set."
             ],
             namespace: [
               type: :string,
               default: "default",
               doc: "The namespace that computers' pods run in."
             ],
             prefix: [
               type: :string,
               default: "wardrik",
               doc:
                 "What its pods' names start with: up to 16 lowercase letters, digits and single hyphens. Every pod in the namespace with this prefix is deleted when it's unused, so give each deployment that shares a namespace its own."
             ],
             pull_secrets: [
               type: {:list, :string},
               default: [],
               doc:
                 "The names of Secrets in the namespace that log in to private registries, of type `kubernetes.io/dockerconfigjson`. Each pod lists them all as `imagePullSecrets`."
             ],
             wait: [
               type: :pos_integer,
               default: :timer.minutes(5),
               doc:
                 "The most milliseconds to wait for a new pod to run, which includes pulling its image."
             ],
             conn_options: [
               type: :keyword_list,
               default: [],
               doc:
                 "Options that `K8s.Conn.from_file/2` takes, merged into the connection, such as `insecure_skip_tls_verify: true`."
             ]
           )

  # The moduledoc lists the options from the schema above.
  # credo:disable-for-next-line Credo.Check.Readability.StrictModuleLayout
  @moduledoc """
  Runs computers as pods in a Kubernetes cluster, one pod for each computer.

      adapter: {WardrikComputer.Kubernetes, namespace: "computers"}

  Without `:kubeconfig`, the daemon uses the service account of the pod it runs in. The service
  account needs a Role in the namespace that allows `get`, `list`, `create`, `patch` and `delete`
  on `pods`, and `create` and `get` on `pods/exec`.

    * Each computer is a pod named for the prefix and the computer's ID. Its one container is named
      `computer`, starts from the template's image, and waits. Commands run in it through `exec`.
    * The pod's CPU and memory requests and limits are the template's `cpus` and `memory_gb`.
    * The pod gets no service account token, so commands can't call the Kubernetes API.
    * Kubernetes can't fork a prepared pod, so each new computer pulls the image and runs the
      template's `setup` itself. Calls that need the same new computer at once all wait for the one
      setup. A long setup belongs in the image instead.
    * Kubernetes has no checkpoints, and a pod doesn't sleep. A computer's processes and files
      stay until it's deleted.
    * If the container stops, for example when it runs out of memory, the computer fails, and each
      call says to delete it and start the work again. Kubernetes doesn't restart it, because a
      restart would lose what `setup` installed.
    * A URL from `computer_serve` is the pod's address, which opens only inside the cluster. The
      app doesn't start again if it stops.
    * Kubernetes can't limit a pod to domains, so a template with `:network` rules doesn't open.
      Limit what computers reach with the cluster's own NetworkPolicy or egress rules: each pod has
      the label `computer-prefix` with the prefix.
    * A command's environment variables and a file's content are sent on standard input, so they
      never appear in the URL of an `exec` request.
    * The kubeconfig is read for each request, so a changed file works at once.

  ## Options

  #{NimbleOptions.docs(@options)}
  """

  @behaviour WardrikComputer.Adapter

  alias WardrikComputer.Command
  alias WardrikComputer.Computer
  alias WardrikComputer.Entry
  alias WardrikComputer.File
  alias WardrikComputer.Job
  alias WardrikComputer.Kubernetes.Exec
  alias WardrikComputer.Output
  alias WardrikComputer.Script
  alias WardrikComputer.Service
  alias WardrikComputer.Template
  alias WardrikComputer.Unavailable

  @container "computer"
  @prefix_label "computer-prefix"
  @ready_label "computer-ready"
  @used_at "computer-used-at"
  @pause 1_000
  @touch_every :timer.hours(1)
  @write_timeout :timer.minutes(2)
  @setup_timeout :timer.minutes(30)
  @pull_failures ["ErrImagePull", "ImagePullBackOff", "InvalidImageName", "ErrImageNeverPull"]
  @config_failures ["CreateContainerConfigError", "CreateContainerError"]

  @base_image "mcr.microsoft.com/devcontainers/base:ubuntu-24.04@sha256:d94c97dd9cacf183d0a6fd12a8e87b526e9e928307674ae9c94139139c0c6eae"

  @doc """
  Returns the options of a template for a computer that can build most projects, for
  `WardrikComputer.Template.new!/2`.

  The computer starts from the dev containers' Ubuntu base image, with git, curl and a user named
  `vscode` who can use `sudo`. Commands run as root in `/workspace`. An agent installs what a
  project needs with `apt-get`.

      templates: [linux: WardrikComputer.Kubernetes.base_template()]
  """
  @spec base_template() :: keyword()
  def base_template, do: [image: @base_image, setup: [], directory: "/workspace"]

  @impl true
  def open(%Computer{} = computer, opts) do
    with {:ok, settings} <- connect(opts),
         :ok <- check_network(computer.template),
         do: open(settings, computer, tries(settings))
  end

  @impl true
  def run(id, %Command{} = command, opts) do
    with {:ok, settings} <- connect(opts) do
      variables = Enum.map_join(command.env, &export/1)
      argv = Script.build_argv("input-run", command.argv)

      settings
      |> target(id)
      |> Exec.run(argv, encode_input(variables), timeout: command.timeout)
    end
  end

  @impl true
  def write(id, %File{} = file, opts) do
    with {:ok, settings} <- connect(opts) do
      argv = Script.build_argv("file-write", [file.path])

      settings
      |> target(id)
      |> Exec.run(argv, encode_input(file.content), timeout: @write_timeout)
      |> check_written(file.path)
    end
  end

  @impl true
  def serve(id, %Service{} = service, opts) do
    with {:ok, settings} <- connect(opts),
         {:ok, pod} <- find_pod(settings, id),
         :ok <- start_service(settings, id, service),
         do: build_url(pod, service)
  end

  @impl true
  def delete(id, opts) do
    with {:ok, settings} <- connect(opts) do
      operation =
        K8s.Client.delete("v1", "Pod",
          namespace: settings.namespace,
          name: name_pod(settings, id)
        )

      settings.conn
      |> K8s.Client.run(operation)
      |> check_deleted()
    end
  end

  @impl true
  def list(opts) do
    with {:ok, settings} <- connect(opts) do
      operation =
        "v1"
        |> K8s.Client.list("Pod", namespace: settings.namespace)
        |> K8s.Selector.label({@prefix_label, settings.prefix})

      settings.conn
      |> K8s.Client.run(operation)
      |> read_pods(settings)
    end
  end

  defp connect(opts) do
    opts = NimbleOptions.validate!(opts, @options)

    with {:ok, conn} <- build_conn(opts) do
      {:ok,
       %{
         conn: conn,
         namespace: opts[:namespace],
         prefix: opts[:prefix],
         pull_secrets: opts[:pull_secrets],
         wait: opts[:wait],
         options: opts
       }}
    end
  end

  defp build_conn(opts) do
    conn_options =
      opts
      |> Keyword.take([:context])
      |> Keyword.merge(opts[:conn_options])

    opts[:kubeconfig]
    |> read_conn(conn_options)
    |> check_conn(opts[:kubeconfig])
  end

  defp read_conn(nil, conn_options), do: K8s.Conn.from_service_account(conn_options)
  defp read_conn(path, conn_options), do: K8s.Conn.from_file(path, conn_options)

  defp check_conn({:ok, conn}, _path), do: {:ok, conn}

  defp check_conn({:error, _reason}, nil),
    do:
      {:error,
       "Computers can't run: the daemon has no kubeconfig and doesn't run in a Kubernetes pod."}

  defp check_conn({:error, reason}, path),
    do:
      {:error, "Computers can't run: the kubeconfig #{path} can't be read (#{inspect(reason)})."}

  defp check_network(%Template{network: :open}), do: :ok

  defp check_network(%Template{name: name}),
    do:
      {:error,
       "The computer #{name} has network rules, and Kubernetes can't limit a pod to domains. Remove `network` from the computer, and limit its pods with the cluster's own rules."}

  defp tries(settings), do: div(settings.wait, @pause)

  defp open(settings, computer, tries) do
    case find_or_create(settings, computer) do
      {:starting, _pod} when tries > 0 ->
        Process.sleep(@pause)
        open(settings, computer, tries - 1)

      {:starting, pod} ->
        raise Unavailable,
              "The computer #{computer.id} is still starting (#{describe_waiting(pod)})."

      {:running, pod} ->
        set_up(settings, computer, pod)

      result ->
        result
    end
  end

  defp find_or_create(settings, computer) do
    case get_pod(settings, computer.id) do
      {:ok, pod} -> check_pod(settings, computer, pod)
      {:error, :not_found} -> create_pod(settings, computer)
      {:error, message} -> {:error, message}
    end
  end

  defp get_pod(settings, id) do
    operation =
      K8s.Client.get("v1", "Pod", namespace: settings.namespace, name: name_pod(settings, id))

    settings.conn
    |> K8s.Client.run(operation)
    |> read_answer()
  end

  defp create_pod(settings, computer) do
    pod = build_pod(settings, computer)

    case read_answer(K8s.Client.run(settings.conn, K8s.Client.create(pod))) do
      {:ok, pod} -> {:starting, pod}
      {:error, :already_exists} -> {:starting, pod}
      {:error, message} -> {:error, message}
    end
  end

  defp build_pod(settings, computer) do
    template = computer.template
    resources = %{"cpu" => to_string(template.cpus), "memory" => "#{template.memory_gb}Gi"}
    pull_secrets = for name <- settings.pull_secrets, do: %{"name" => name}

    %{
      "apiVersion" => "v1",
      "kind" => "Pod",
      "metadata" => %{
        "name" => name_pod(settings, computer.id),
        "namespace" => settings.namespace,
        "labels" => %{@prefix_label => settings.prefix},
        "annotations" => %{@used_at => format_now()}
      },
      "spec" => %{
        "automountServiceAccountToken" => false,
        "enableServiceLinks" => false,
        "restartPolicy" => "Never",
        "terminationGracePeriodSeconds" => 1,
        "imagePullSecrets" => pull_secrets,
        "containers" => [
          %{
            "name" => @container,
            "image" => template.image,
            "command" => [
              "sh",
              "-c",
              "trap 'exit 0' TERM; while :; do sleep 3600 & wait $!; done"
            ],
            "resources" => %{"requests" => resources, "limits" => resources}
          }
        ]
      }
    }
  end

  defp check_pod(_settings, computer, %{"status" => %{"phase" => phase}} = pod)
       when phase in ["Failed", "Succeeded"] do
    {:error,
     "The computer #{computer.id} stopped: #{describe_stop(pod)} Delete it, then start the work again."}
  end

  defp check_pod(
         settings,
         _computer,
         %{"metadata" => %{"labels" => %{@ready_label => "true"}}} = pod
       ),
       do: touch(settings, pod)

  defp check_pod(settings, computer, %{"status" => %{"phase" => "Running"}} = pod),
    do: check_container(settings, computer, pod)

  defp check_pod(settings, computer, pod), do: check_waiting(settings, computer, pod)

  defp check_container(settings, computer, pod) do
    if running?(pod),
      do: {:running, pod},
      else: check_waiting(settings, computer, pod)
  end

  defp running?(pod) do
    pod
    |> container_statuses()
    |> Enum.any?(&Map.has_key?(&1["state"] || %{}, "running"))
  end

  defp check_waiting(settings, computer, pod) do
    reason =
      pod
      |> container_statuses()
      |> Enum.find_value(&get_in(&1, ["state", "waiting", "reason"]))

    stop_waiting(reason, settings, computer, pod)
  end

  defp stop_waiting(reason, settings, computer, pod) when reason in @pull_failures do
    :ok = delete(computer.id, settings.options)

    {:error,
     "The image #{computer.template.image} can't be pulled (#{describe_waiting(pod)}). Check the image's name, and that `pull_secrets` names a login for its registry."}
  end

  defp stop_waiting(reason, settings, computer, pod) when reason in @config_failures do
    :ok = delete(computer.id, settings.options)
    {:error, "The computer #{computer.id} can't start (#{describe_waiting(pod)})."}
  end

  defp stop_waiting(_reason, _settings, _computer, pod), do: {:starting, pod}

  defp container_statuses(pod), do: get_in(pod, ["status", "containerStatuses"]) || []

  defp describe_waiting(pod) do
    statuses = container_statuses(pod)
    conditions = get_in(pod, ["status", "conditions"]) || []

    Enum.find_value(statuses, &get_in(&1, ["state", "waiting", "message"])) ||
      Enum.find_value(conditions, & &1["message"]) ||
      "it's #{get_in(pod, ["status", "phase"]) || "Pending"}"
  end

  defp describe_stop(pod) do
    terminated =
      pod
      |> container_statuses()
      |> Enum.find_value(&get_in(&1, ["state", "terminated"]))

    describe_terminated(terminated, pod)
  end

  defp describe_terminated(nil, pod), do: (get_in(pod, ["status", "reason"]) || "it ended") <> "."

  defp describe_terminated(terminated, _pod),
    do: "#{terminated["reason"]}, with exit code #{terminated["exitCode"]}."

  defp set_up(settings, computer, pod) do
    computer.template.setup
    |> Enum.with_index()
    |> Enum.reduce_while(:ok, fn {script, index}, :ok ->
      job = %Job{
        key: "setup-#{index}",
        script: script,
        directory: computer.template.directory,
        timeout: @setup_timeout
      }

      job
      |> Job.run(computer.id, {__MODULE__, settings.options})
      |> check_setup(script, settings, computer)
    end)
    |> mark_ready(settings, pod)
  end

  defp check_setup({:finished, %Output{status: 0}}, _script, _settings, _computer),
    do: {:cont, :ok}

  defp check_setup(outcome, script, settings, computer) do
    _deleted = delete(computer.id, settings.options)
    [line | _rest] = String.split(script, "\n")
    {:halt, {:error, "The template's setup failed at `#{line}`. #{describe_setup(outcome)}"}}
  end

  defp describe_setup({:finished, %Output{status: status, text: text}}),
    do: "It exited with status #{status}:\n\n#{text}"

  defp describe_setup({:expired, text}),
    do: "It was stopped after #{div(@setup_timeout, 60_000)} minutes:\n\n#{text}"

  defp describe_setup({:lost, text}), do: "The computer restarted while it ran:\n\n#{text}"
  defp describe_setup({:error, message}), do: message

  defp mark_ready(:ok, settings, pod) do
    settings
    |> patch_metadata(pod, %{"labels" => %{@ready_label => "true"}})
    |> drop_result()
  end

  defp mark_ready(error, _settings, _pod), do: error

  defp touch(settings, pod) do
    used_at = read_used_at(pod)
    since = DateTime.diff(DateTime.utc_now(), used_at, :millisecond)

    if since > @touch_every,
      do:
        drop_result(
          patch_metadata(settings, pod, %{"annotations" => %{@used_at => format_now()}})
        ),
      else: :ok
  end

  defp patch_metadata(settings, pod, metadata) do
    change = %{
      "apiVersion" => "v1",
      "kind" => "Pod",
      "metadata" =>
        Map.merge(metadata, %{
          "name" => pod["metadata"]["name"],
          "namespace" => settings.namespace
        })
    }

    settings.conn
    |> K8s.Client.run(K8s.Client.patch(change))
    |> read_answer()
  end

  defp find_pod(settings, id) do
    case get_pod(settings, id) do
      {:error, :not_found} -> {:error, "The computer doesn't exist."}
      result -> result
    end
  end

  defp drop_result({:ok, _result}), do: :ok

  defp drop_result({:error, :not_found}),
    do: {:error, "The computer was deleted while it started."}

  defp drop_result({:error, message}), do: {:error, message}

  defp target(settings, id) do
    %Exec{
      conn: settings.conn,
      namespace: settings.namespace,
      pod: name_pod(settings, id),
      container: @container
    }
  end

  defp export({name, value}) do
    quoted = String.replace(value, "'", ~S('\''))
    "export #{name}='#{quoted}'\n"
  end

  defp encode_input(content) do
    encoded = Base.encode64(content)
    "#{byte_size(encoded)}\n" <> encoded
  end

  defp check_written({:ok, %Output{status: 0}}, _path), do: :ok

  defp check_written({:ok, %Output{text: text}}, path),
    do: {:error, "#{path} can't be written: #{String.trim(text)}"}

  defp check_written({:error, message}, _path), do: {:error, message}

  defp start_service(settings, id, service) do
    argv = Script.build_argv("service-start", [service.name, service.directory | service.argv])
    command = %Command{argv: argv, timeout: @write_timeout}

    case run(id, command, settings.options) do
      {:ok, %Output{status: 0}} -> :ok
      {:ok, %Output{text: text}} -> {:error, "#{service.name} can't start: #{String.trim(text)}"}
      {:error, message} -> {:error, message}
    end
  end

  defp build_url(%{"status" => %{"podIP" => ip}}, service) when is_binary(ip),
    do: {:ok, "http://#{ip}:#{service.port}"}

  defp build_url(_pod, service),
    do: {:error, "The computer has no address for #{service.name} yet."}

  defp check_deleted({:ok, _pod}), do: :ok

  defp check_deleted(result) do
    result
    |> read_answer()
    |> accept_missing()
  end

  defp accept_missing({:error, :not_found}), do: :ok
  defp accept_missing(result), do: result

  defp read_pods({:ok, %{"items" => pods}}, settings),
    do: {:ok, Enum.map(pods, &build_entry(settings, &1))}

  defp read_pods(result, _settings), do: read_answer(result)

  defp build_entry(settings, pod) do
    %Entry{
      id: String.replace_prefix(pod["metadata"]["name"], settings.prefix <> "-", ""),
      used_at: read_used_at(pod)
    }
  end

  defp read_used_at(%{"metadata" => metadata}) do
    {:ok, used_at, _offset} =
      DateTime.from_iso8601(metadata["annotations"][@used_at] || metadata["creationTimestamp"])

    used_at
  end

  defp read_answer({:ok, answer}), do: {:ok, answer}
  defp read_answer({:error, %K8s.Client.APIError{reason: "NotFound"}}), do: {:error, :not_found}

  defp read_answer({:error, %K8s.Client.APIError{reason: "AlreadyExists"}}),
    do: {:error, :already_exists}

  defp read_answer({:error, %K8s.Client.APIError{message: message}}), do: {:error, message}

  defp read_answer({:error, error}),
    do: raise(Unavailable, "The Kubernetes API can't be reached: #{Exception.message(error)}")

  defp name_pod(settings, id), do: settings.prefix <> "-" <> id

  defp format_now do
    DateTime.utc_now()
    |> DateTime.truncate(:second)
    |> DateTime.to_iso8601()
  end
end
