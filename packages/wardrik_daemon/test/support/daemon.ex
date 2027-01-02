defmodule WardrikDaemon.Test do
  @moduledoc "Writes a daemon's files under a test's own directory, and starts it there."

  import ExUnit.Assertions, only: [assert_receive: 2]
  import ExUnit.Callbacks, only: [start_supervised!: 1]

  @model "anthropic:claude-haiku-4-5"

  def model, do: @model

  @doc """
  Starts a `Wardrik.Testing.Model` named `:fake`, with no answers yet. `:models` is the `models:`
  line of config.yaml that sends `model/0`'s calls to it.
  """
  def fake_model(context) do
    fake = start_supervised!({Wardrik.Testing.Model, []})
    endpoint = Wardrik.Testing.Model.endpoint(fake)

    models =
      ~s(models: {endpoints: {"#{@model}": ) <>
        ~s({model: "#{endpoint[:model]}", base_url: "#{endpoint[:base_url]}"}}})

    Map.merge(context, %{fake: fake, models: models})
  end

  def dirs(context) do
    root =
      Path.join(
        System.tmp_dir!(),
        "wardrik_daemon #{System.pid()}_#{System.unique_integer([:positive])}"
      )

    File.rm_rf!(root)
    ExUnit.Callbacks.on_exit(fn -> File.rm_rf!(root) end)

    env = %{
      "HOME" => root,
      "WARDRIK_CONFIG_DIR" => Path.join(root, "config"),
      "WARDRIK_DATA_HOME" => Path.join(root, "data"),
      "WARDRIK_STATE_DIR" => Path.join(root, "state"),
      # Not the name of a daemon running on this machine.
      "RELEASE_NODE" => "wardrik-test-#{System.unique_integer([:positive])}@localhost"
    }

    Map.merge(context, %{root: root, env: env})
  end

  def write(%{env: env}, name, text) do
    path = Path.join(env["WARDRIK_CONFIG_DIR"], name)

    path
    |> Path.dirname()
    |> File.mkdir_p!()

    File.write!(path, text)
    path
  end

  @doc """
  A stand-in browser: a script that writes the arguments it's run with to a FIFO. Its path has
  no spaces, because `BROWSER` is a command.
  """
  def browser do
    dir =
      Path.join(
        System.tmp_dir!(),
        "wardrik_browser_#{System.pid()}_#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(dir)
    ExUnit.Callbacks.on_exit(fn -> File.rm_rf!(dir) end)

    fifo = Path.join(dir, "opened")
    {_out, 0} = System.cmd("mkfifo", [fifo])
    script = Path.join(dir, "browser")
    File.write!(script, "#!/bin/sh\necho \"$@\" > '#{fifo}'\n")
    File.chmod!(script, 0o755)
    %{script: script, fifo: fifo}
  end

  @doc "Starts reading `browser`'s next run. Returns a function that waits for its arguments."
  def start_reading(browser) do
    port =
      Port.open({:spawn_executable, System.find_executable("cat")}, [
        :binary,
        args: [browser.fifo]
      ])

    # A cat no browser wrote to would wait on the FIFO for good, holding the test run's output.
    {:os_pid, cat} = Port.info(port, :os_pid)

    ExUnit.Callbacks.on_exit(fn ->
      System.cmd("kill", [to_string(cat)], stderr_to_stdout: true)
    end)

    fn ->
      assert_receive {^port, {:data, args}}, 5_000
      String.trim(args)
    end
  end

  @doc """
  Returns a port no other test of this run gets, and that nothing listens on now.

  Ports come from a counter below the system's ephemeral range, so neither another test nor an
  outgoing connection takes the port before the test's daemon listens on it.
  """
  def free_port do
    port =
      __MODULE__.Ports
      |> :persistent_term.get()
      |> :atomics.add_get(1, 1)

    case :gen_tcp.listen(port, []) do
      {:ok, socket} ->
        :ok = :gen_tcp.close(socket)
        port

      {:error, :eaddrinuse} ->
        free_port()
    end
  end

  @doc """
  Sets up `free_port/0`. Its ports start at a place this OS process picks, so two test runs on
  one machine seldom meet.
  """
  def start_ports do
    ports = :atomics.new(1, [])
    pid = List.to_integer(:os.getpid())
    :ok = :atomics.put(ports, 1, 20_000 + rem(pid, 50) * 200)
    :persistent_term.put(__MODULE__.Ports, ports)
  end

  @doc "Starts the Postgres store the suite shares, where `DATABASE_URL` is set."
  def start_store do
    with url when is_binary(url) <- System.get_env("DATABASE_URL") do
      children = [{Wardrik.Store, Wardrik.Store.Ecto.new(url: url)}]
      {:ok, _supervisor} = Supervisor.start_link(children, strategy: :one_for_one)
    end
  end

  defp store(context) do
    if System.get_env("DATABASE_URL") do
      ecto = Wardrik.Store.Ecto.new(repo: Wardrik.Store.Ecto.Repo)
      Wardrik.Store.scope(ecto, "t#{System.unique_integer([:positive])}")
    else
      Wardrik.Store.ETS.new(name: :"store #{context.test}")
    end
  end

  @doc "Makes the agent `name` for `owner`, as the daemon's route does, and returns its ID."
  def agent(context, owner, name, definition \\ [model: @model]) do
    {:ok, record} =
      WardrikDaemon.AgentRecords.create(context.daemon_store,
        owner: owner,
        name: name,
        source: :api
      )

    {:ok, _agent} = Wardrik.Agent.define(context.admin, record.id, definition)
    record.id
  end

  @doc """
  Returns the ID of a record for `label`, such as `"payments/@ana/notes"`: owned by `payments/@ana`,
  and named after the whole label, so labels never share a name. Makes it the first time.
  """
  def ensure_record(context, label) do
    {owner, _name} =
      label
      |> String.split("/")
      |> Enum.split(-1)

    owner = Enum.join(owner, "/")

    name =
      label
      |> String.replace("@", "")
      |> String.replace("/", "-")

    org = WardrikDaemon.Owners.org(owner)

    case WardrikDaemon.AgentRecords.fetch_by_name(context.daemon_store, org, name) do
      {:ok, record} ->
        record.id

      :error ->
        {:ok, record} =
          WardrikDaemon.AgentRecords.create(context.daemon_store,
            owner: owner,
            name: name,
            source: :api
          )

        record.id
    end
  end

  @doc "Returns the ID of the agent called `name` in `org`."
  def id(context, org, name) do
    {:ok, record} = WardrikDaemon.AgentRecords.fetch_by_name(context.daemon_store, org, name)
    record.id
  end

  @doc "Returns docs read from `WardrikDaemon.Test.DocsSite`, at a URL of their own."
  def docs do
    url = "http://docs.test/#{System.unique_integer([:positive])}.json"
    %WardrikDaemon.Docs{url: url, req_options: [plug: &WardrikDaemon.Test.DocsSite.call/1]}
  end

  @doc """
  Starts a daemon for the test.

  The daemon waits 100 ms for open requests as it stops, which keeps tests with open streams short.
  A test whose own request restarts the daemon needs the answer to that request, so the test sets a
  longer `:shutdown_timeout` with a tag.
  """
  def start_daemon(context) do
    name = :"wardrik #{context.test}"
    store = Map.get_lazy(context, :store, fn -> store(context) end)
    docs = docs()
    ref = :telemetry_test.attach_event_handlers(self(), [[:wardrik_daemon, :started]])

    {_pid, log} =
      ExUnit.CaptureLog.with_log(fn ->
        pid =
          start_supervised!(
            {WardrikDaemon.Server,
             env: context.env,
             name: name,
             store: store,
             capabilities: [echo: WardrikDaemon.Test.Tools],
             docs: docs,
             shutdown_timeout: Map.get(context, :shutdown_timeout, 100)}
          )

        # Daemons of other tests start too.
        assert_receive(
          {[:wardrik_daemon, :started], ^ref, _measurements, %{wardrik: ^name}},
          20_000
        )

        pid
      end)

    admin = WardrikDaemon.Agents.scope(wardrik: name)

    Map.merge(context, %{
      wardrik: name,
      docs: docs,
      admin: admin,
      daemon_store: Wardrik.Store.scope(store, "wardrik_daemon"),
      log: log
    })
  end
end

defmodule WardrikDaemon.Test.DocsSite do
  @moduledoc "A documentation site with two pages, served to `Req` as a plug."

  @pages [
    %{
      "title" => "Triggers",
      "description" => "Start an agent on a clock, a feed or a webhook.",
      "url" => "https://docs.wardrik.tech/build/triggers/",
      "markdown" => "A trigger starts a run. Use `every` for a clock."
    },
    %{
      "title" => "Agent files",
      "description" => "Define agents in Markdown files.",
      "url" => "https://docs.wardrik.tech/reference/agent-files/",
      "markdown" => "Edit an agent file in the agents directory, then wardrik reload."
    }
  ]

  @doc "Answers every request with the pages."
  def call(conn), do: Req.Test.json(conn, %{"pages" => @pages})
end

defmodule WardrikDaemon.Test.Tools do
  @moduledoc "A capability with one tool, `echo`."
  @behaviour Wardrik.Capability

  @impl Wardrik.Capability
  def tools(_context, _opts) do
    [
      Wardrik.Tool.new!(
        name: "echo",
        description: "Echoes text",
        schema: [text: [type: :string]],
        run: fn args, _context -> {:ok, Map.get(args, :text, "")} end
      )
    ]
  end
end
