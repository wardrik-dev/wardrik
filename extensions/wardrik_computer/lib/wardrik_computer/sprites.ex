defmodule WardrikComputer.Sprites do
  @options NimbleOptions.new!(
             token: [
               type: :string,
               doc: "A Sprites access token. Required unless `:keys` is set."
             ],
             keys: [
               type: {:tuple, [:atom, :any]},
               doc:
                 "A `{module, opts}` tuple for the `Wardrik.Keys` module that gives the token. Each request asks it for the key `SPRITES_TOKEN`, for `:principal`, so a new token works at once."
             ],
             principal: [
               type: {:struct, Wardrik.Principal},
               doc: "Who the keys from `:keys` belong to. Required with `:keys`."
             ],
             prefix: [
               type: :string,
               default: "wardrik",
               doc:
                 "What its Sprites' names start with: up to 16 lowercase letters, digits and single hyphens. Every Sprite whose name starts with it is deleted when it's unused, so give each deployment in an organization its own."
             ],
             registries: [
               type: {:map, :string, :string},
               default: %{},
               doc:
                 "The private registries that images come from. Each entry maps a registry's host to the name of the key that holds its login, such as `%{\"ghcr.io\" => \"GHCR_LOGIN\"}`. The key's value is `USER:TOKEN`. Each Sprite that a template prepares from an image on that host asks `:keys` for the key, so a new login works at once. Docker Hub's host is `docker.io`. Requires `:keys`."
             ],
             wait: [
               type: :pos_integer,
               default: :timer.minutes(1),
               doc:
                 "The most milliseconds to wait for a Sprite that another call is creating or deleting."
             ],
             base_url: [
               type: :string,
               default: "https://api.sprites.dev",
               doc: "Where the Sprites API is."
             ],
             req_options: [
               type: :keyword_list,
               default: [],
               doc: "Merged into every `Req` request."
             ]
           )

  # The moduledoc lists the options from the schema above.
  # credo:disable-for-next-line Credo.Check.Readability.StrictModuleLayout
  @moduledoc """
  Runs computers on [Sprites](https://docs.fly.io/sprites).

      adapter: {WardrikComputer.Sprites, token: System.fetch_env!("SPRITES_TOKEN")}

  The organization needs Sprites 2 with custom images. Create a token with
  `fly tokens create sprites --org ORG --expiry 720h`. Sprites doesn't let a token made with
  `--name-prefix` choose an image, so such a token can't create computers.
  `--max-sprites` counts every attempt to create a Sprite for as long as the token lives, so a token
  made with it stops creating computers in the end.

    * Without a token, each tool call says that one is missing, and `list/1` returns no computers.
    * The first computer for a template prepares a Sprite: it pulls the image, runs `setup`, sets
      the network rules and saves a checkpoint. Each computer is a fork of that checkpoint, so later
      ones start in seconds. Changing the template prepares another.
    * Calls that need the same new computer at once all get it. One creates it, and the others wait.
    * A Sprite sleeps about 30 seconds after the last command or connection, and the next call
      wakes it. Its processes are kept while it sleeps. After a long sleep, Sprites may keep only
      the files. Apps started with `computer_serve` then start again.
    * Sprites takes at most 8 KB in one argument, so a longer command is sent in pieces that `sh`
      joins. Linux still limits a command to about 128 KB.
    * A URL from `computer_serve` opens only for admins of the Fly organization who are signed in.
    * A template with `:network` rules also reaches the hosts that its image's registry serves
      the image from, so its computers can pull the image again.

  ## Options

  #{NimbleOptions.docs(@options)}
  """

  @behaviour WardrikComputer.Adapter

  alias WardrikComputer.Command
  alias WardrikComputer.Computer
  alias WardrikComputer.Entry
  alias WardrikComputer.File
  alias WardrikComputer.Job
  alias WardrikComputer.Key
  alias WardrikComputer.Output
  alias WardrikComputer.Service
  alias WardrikComputer.Sprites.Client
  alias WardrikComputer.Template
  alias WardrikComputer.Unavailable

  @token %Key{name: "SPRITES_TOKEN", option: :token, when_missing: "Computers can't run"}
  @checkpoint "ready"
  @pause 1_000
  @most_output 10_485_760
  @longest_argument 8_192
  @piece 2_048
  @linux_limit 131_072
  @setup_timeout :timer.minutes(30)
  @docker_hub "docker.io"
  @image_hosts %{
    "docker.io" => ["*.docker.io", "production.cloudflare.docker.com"],
    "ghcr.io" => ["ghcr.io", "pkg-containers.githubusercontent.com"]
  }

  @base_image "ghcr.io/superfly/s2-default@sha256:9548be14359ba28b35de72836bfdc3cbb0d7b767c23310f357d7e3cf12813cf6"
  @base_setup [
    "sudo apt-get update && sudo apt-get install -y postgresql redis-server ffmpeg docker.io docker-compose-v2 cmake",
    "sudo usermod -aG docker sprite",
    "sudo -u postgres psql -c \"ALTER USER postgres PASSWORD 'postgres'\" -c 'CREATE ROLE sprite SUPERUSER LOGIN' && sudo -u postgres createdb -O sprite sprite",
    "npm install -g pnpm",
    "cd ~ && npm install playwright && npx playwright install --with-deps chromium"
  ]

  @doc """
  Returns the options of a template for a computer that can build and check most projects from
  scratch, for `WardrikComputer.Template.new!/2`.

  The computer starts from the Sprites base image: Ubuntu with systemd, and a user named `sprite`
  who can use `sudo`. The image has git, `gh`, mise, Node, Bun, Deno, Python with uv, Go, Rust, Ruby,
  Java, Erlang and Elixir, and C and C++ compilers. The template's setup adds Postgres, Redis and
  Docker, which run as services, and ffmpeg, cmake, pnpm, and Playwright with Chromium, so
  `wardrik-app-screenshot` and `wardrik-app-record` work. Commands run in `/home/sprite/workspace`.
  An agent installs another version of a language with mise, such as `mise use node@24`.

  Postgres answers on `localhost` to the user `postgres` with the password `postgres`, and to
  `sprite`, who has a database of the same name, without one. Playwright is installed in
  `/home/sprite`, so a script anywhere in that folder finds it whichever Node it runs on.

  Preparing the template takes about two minutes. Each computer after that starts in seconds.

      templates: [linux: WardrikComputer.Sprites.base_template()]
  """
  @spec base_template() :: keyword()
  def base_template do
    [
      image: @base_image,
      setup: @base_setup,
      directory: "/home/sprite/workspace",
      cpus: 4,
      memory_gb: 8
    ]
  end

  @impl true
  def open(%Computer{} = computer, opts) do
    with {:ok, client} <- new_client(opts),
         do: open(client, computer, opts, div(client.wait, @pause))
  end

  @impl true
  def run(id, %Command{} = command, opts) do
    if Enum.any?(command.argv, &(byte_size(&1) >= @linux_limit)),
      do: {:error, "The command is over 128 KB. Write it to a file first, then run the file."},
      else: send_command(id, command, opts)
  end

  @impl true
  def write(id, %File{} = file, opts) do
    with {:ok, client} <- new_client(opts) do
      client
      |> Client.upload(sprite_path(client, id) <> "/fs/write", file)
      |> drop_result()
    end
  end

  @impl true
  def serve(id, %Service{} = service, opts) do
    with {:ok, client} <- new_client(opts), do: start_service(client, id, service)
  end

  @impl true
  def delete(id, opts) do
    with {:ok, client} <- new_client(opts), do: delete_sprite(client, id)
  end

  @impl true
  def list(opts) do
    case build_client(opts) do
      {:ok, client} -> list_pages(client, nil, [])
      {:error, :not_found} -> {:ok, []}
      {:error, reason} -> {:error, Key.explain(@token, reason)}
    end
  end

  defp start_service(client, id, service) do
    path = sprite_path(client, id) <> "/services/" <> service.name

    definition = %{
      endpoint: %{port: service.port, protocol: "http"},
      process: %{argv: split_long(service.argv), cwd: service.directory},
      restart: "always"
    }

    with {:ok, _events} <- Client.put(client, path, definition),
         {:ok, %{"data" => %{"public_url" => url}}} <- Client.get(client, path) do
      {:ok, url}
    else
      {:ok, _service} -> {:error, "Sprites gave no URL for #{service.name}."}
      {:error, {_code, message}} -> {:error, message}
    end
  end

  defp delete_sprite(client, id) do
    case Client.delete(client, sprite_path(client, id)) do
      {:ok, _deleted} -> :ok
      {:error, {"not_found", _message}} -> :ok
      {:error, {_code, message}} -> {:error, message}
    end
  end

  defp open(client, computer, opts, tries) do
    case find_or_create(client, computer, opts) do
      :busy when tries > 0 ->
        Process.sleep(@pause)
        open(client, computer, opts, tries - 1)

      :busy ->
        raise Unavailable,
              "The computer #{computer.id} is still being created or deleted by another call."

      result ->
        result
    end
  end

  defp find_or_create(client, computer, opts) do
    case Client.get(client, sprite_path(client, computer.id)) do
      {:ok, sprite} -> check_status(sprite)
      {:error, {"not_found", _message}} -> create(client, computer, opts)
      {:error, {_code, message}} -> {:error, message}
    end
  end

  defp send_command(id, command, opts) do
    with {:ok, client} <- new_client(opts), do: post_command(client, id, command)
  end

  defp post_command(client, id, command) do
    body = %{
      argv: split_long(command.argv),
      env: command.env,
      timeout_ms: command.timeout,
      max_output_bytes: @most_output,
      stream: false
    }

    case Client.stream(client, sprite_path(client, id) <> "/exec", body, command.timeout) do
      {:ok, events} -> read_output(events)
      {:error, {_code, message}} -> {:error, message}
    end
  end

  defp split_long(argv) do
    if Enum.any?(argv, &(byte_size(&1) > @longest_argument)), do: join_in_shell(argv), else: argv
  end

  defp join_in_shell(argv) do
    arguments = Enum.map(argv, &split/1)
    {words, _next} = Enum.map_reduce(arguments, 1, &name_pieces/2)
    ["sh", "-c", Enum.join(["exec" | words], " "), "sh" | Enum.concat(arguments)]
  end

  defp split(""), do: [""]

  defp split(argument) do
    argument
    |> String.codepoints()
    |> Enum.chunk_every(@piece)
    |> Enum.map(&Enum.join/1)
  end

  defp name_pieces(pieces, first) do
    next = first + length(pieces)
    names = Enum.map_join(first..(next - 1), &"${#{&1}}")
    {~s("#{names}"), next}
  end

  defp new_client(opts) do
    with {:error, reason} <- build_client(opts), do: {:error, Key.explain(@token, reason)}
  end

  defp build_client(opts) do
    opts = NimbleOptions.validate!(opts, @options)
    with {:ok, token} <- Key.fetch(@token, opts), do: {:ok, Client.new(token, opts)}
  end

  defp sprite_path(client, id), do: "/v1/sprites/" <> name_sprite(client, id)
  defp name_sprite(client, id), do: client.prefix <> "-" <> id

  defp check_status(%{"status" => "deleting"}), do: :busy

  defp check_status(%{"status" => "error"} = sprite),
    do:
      {:error,
       "The computer failed: #{sprite["last_error_message"]} Delete it, then start the work again."}

  defp check_status(_sprite), do: :ok

  defp create(client, computer, opts) do
    prepared = name_prepared(computer.template)

    case fork(client, prepared, computer.id) do
      {:error, {code, _message}} when code in ["not_found", "checkpoint_not_found"] ->
        with :ok <- prepare(client, prepared, computer.template, opts) do
          client
          |> fork(prepared, computer.id)
          |> check_fork()
        end

      result ->
        check_fork(result)
    end
  end

  defp name_prepared(template) do
    fields = Map.drop(template, [:name, :secrets])
    "prepared-" <> Computer.digest(fields)
  end

  defp fork(client, prepared, id) do
    body = %{id: @checkpoint, new_sprite_name: name_sprite(client, id)}
    Client.stream(client, sprite_path(client, prepared) <> "/fork", body)
  end

  defp check_fork({:error, {code, _message}})
       when code in ["already_exists", "idempotency_conflict"],
       do: :busy

  defp check_fork(result), do: drop_result(result)

  defp prepare(client, prepared, template, opts) do
    with :ok <- create_sprite(client, prepared, template, opts),
         :ok <- set_up(client, prepared, template, opts),
         :ok <- limit_network(client, prepared, template) do
      client
      |> Client.stream(sprite_path(client, prepared) <> "/checkpoint", %{id: @checkpoint})
      |> accept("checkpoint_already_exists")
    end
  end

  defp create_sprite(client, prepared, template, opts) do
    config = %{
      image_url: template.image,
      max_cpus: template.cpus,
      max_ram_gb: template.memory_gb,
      auto_idle: "suspend"
    }

    with {:ok, config} <- log_in(config, template.image, opts) do
      client
      |> Client.post("/v1/sprites", %{name: name_sprite(client, prepared), config: config})
      |> check_created(client, prepared)
    end
  end

  defp check_created({:error, {"already_exists", _message}}, client, prepared) do
    case Client.get(client, sprite_path(client, prepared)) do
      {:ok, sprite} -> check_status(sprite)
      {:error, {"not_found", _message}} -> :busy
      {:error, {_code, message}} -> {:error, message}
    end
  end

  defp check_created(result, _client, _prepared), do: drop_result(result)

  defp log_in(config, image, opts) do
    registry = find_registry(image)

    found =
      opts
      |> Keyword.get(:registries, %{})
      |> Map.fetch(registry)

    case found do
      {:ok, name} -> fetch_login(config, image, name, opts)
      :error -> {:ok, config}
    end
  end

  defp fetch_login(config, image, name, opts) do
    key = %Key{name: name, option: :login, when_missing: "The image #{image} can't be pulled"}

    case Key.fetch(key, Keyword.take(opts, [:keys, :principal])) do
      {:ok, login} -> {:ok, Map.put(config, :image_auth, Base.encode64(login))}
      {:error, reason} -> {:error, Key.explain(key, reason)}
    end
  end

  defp find_registry(image) do
    case String.split(image, "/", parts: 2) do
      [host, _path] -> read_host(host)
      [_name] -> @docker_hub
    end
  end

  defp read_host(host) do
    if host == "localhost" or String.contains?(host, [".", ":"]),
      do: host,
      else: @docker_hub
  end

  defp set_up(client, prepared, template, opts) do
    template.setup
    |> Enum.with_index()
    |> Enum.reduce_while(:ok, fn {script, index}, :ok ->
      job = %Job{
        key: "setup-#{index}",
        script: script,
        directory: template.directory,
        timeout: @setup_timeout
      }

      job
      |> Job.run(prepared, {__MODULE__, opts})
      |> check_setup(script, client, prepared)
    end)
  end

  defp check_setup({:finished, %Output{status: 0}}, _script, _client, _prepared), do: {:cont, :ok}

  defp check_setup(outcome, script, client, prepared) do
    _deleted = Client.delete(client, sprite_path(client, prepared))
    [line | _rest] = String.split(script, "\n")
    {:halt, {:error, "The template's setup failed at `#{line}`. #{describe(outcome)}"}}
  end

  defp describe({:finished, %Output{status: status, text: text}}),
    do: "It exited with status #{status}:\n\n#{text}"

  defp describe({:expired, text}),
    do: "It was stopped after #{div(@setup_timeout, 60_000)} minutes:\n\n#{text}"

  defp describe({:lost, text}), do: "The computer restarted while it ran:\n\n#{text}"
  defp describe({:error, message}), do: message

  defp limit_network(_client, _prepared, %Template{network: :open}), do: :ok

  defp limit_network(client, prepared, template) do
    registry = find_registry(template.image)
    hosts = Map.get(@image_hosts, registry, [registry])
    domains = Enum.uniq(template.network ++ hosts)
    rules = for domain <- domains, do: %{domain: domain, action: "allow"}

    case Client.post(client, sprite_path(client, prepared) <> "/policy/network", %{rules: rules}) do
      {:error, {_code, "network_policy_update_in_progress"}} -> :busy
      result -> drop_result(result)
    end
  end

  defp accept({:error, {code, _message}}, code), do: :ok
  defp accept(result, _code), do: drop_result(result)

  defp drop_result({:ok, _result}), do: :ok
  defp drop_result({:error, {_code, message}}), do: {:error, message}

  defp read_output(events) do
    case Enum.find(events, &(&1["type"] == "exec")) do
      nil -> raise Unavailable, "Sprites ended the command's answer early."
      %{"exit_status" => status} = event -> {:ok, build_output(status, event)}
    end
  end

  defp build_output(status, event),
    do: %Output{status: status, text: event["stdout"] <> event["stderr"]}

  defp list_pages(client, token, entries) do
    params =
      [prefix: client.prefix <> "-", max_results: 500] ++
        if(token, do: [continuation_token: token], else: [])

    case Client.get(client, "/v1/sprites", params) do
      {:ok, %{"sprites" => sprites} = page} ->
        entries = entries ++ Enum.map(sprites, &build_entry(client, &1))
        follow(client, page, entries)

      {:error, {_code, message}} ->
        {:error, message}
    end
  end

  defp follow(client, %{"has_more" => true, "next_continuation_token" => token}, entries),
    do: list_pages(client, token, entries)

  defp follow(_client, _page, entries), do: {:ok, entries}

  defp build_entry(client, sprite) do
    %Entry{
      id: String.replace_prefix(sprite["name"], client.prefix <> "-", ""),
      used_at: read_used_at(sprite)
    }
  end

  defp read_used_at(%{"status" => "running"}), do: DateTime.utc_now()

  defp read_used_at(sprite) do
    {:ok, used_at, _offset} =
      DateTime.from_iso8601(sprite["last_running_at"] || sprite["created_at"])

    used_at
  end
end
