defmodule WardrikComputer.Tools do
  @moduledoc false

  alias ReqLLM.Message.ContentPart
  alias Wardrik.Context
  alias WardrikComputer.Command
  alias WardrikComputer.Computer
  alias WardrikComputer.File
  alias WardrikComputer.Job
  alias WardrikComputer.Media
  alias WardrikComputer.Output
  alias WardrikComputer.Script
  alias WardrikComputer.Secrets
  alias WardrikComputer.Service
  alias WardrikComputer.Share
  alias WardrikComputer.Template

  @outside ["outside"]
  @command_seconds 600
  @open_margin :timer.minutes(60)
  @view_timeout :timer.seconds(60)
  @largest_image 2_000_000
  @service_name ~r/\A[a-z0-9]+(-[a-z0-9]+)*\z/

  @work [
    type: :string,
    required: true,
    doc:
      "A short name for this piece of work, such as fix-login. The same name finds the same computer."
  ]

  @write "Write a text file in this work's computer. It replaces a file that's already there, and creates the directories it needs."

  @view "Look at an image in this work's computer, such as one from `wardrik-app-screenshot`. Reads PNG, JPEG, GIF and WebP up to 2 MB."

  @share "Share an image or video from this work's computer, such as a screenshot for a pull request, and get a link to it. Anyone with the link can open it without signing in, so look at the file first and don't share private data. Takes PNG, JPEG, GIF, WebP, MP4 and WebM up to 100 MB. Returns `markdown` to paste into a pull request or comment. If it says until when the file is available, keep that line, because the file is deleted afterwards."

  @delete "Delete this work's computer and everything in it. This can't be undone. Do it when the work is finished, for example when its pull request is merged or closed. Push anything worth keeping first."

  @spec new(map(), Template.t(), String.t()) :: [Wardrik.Tool.t()]
  def new(settings, template, prefix) do
    settings = Map.put(settings, :prefix, prefix)

    [
      run_tool(settings, template),
      write_tool(settings, template),
      view_tool(settings, template)
    ] ++
      share_tools(settings, template) ++
      [
        serve_tool(settings, template),
        delete_tool(settings, template)
      ]
  end

  defp run_tool(
         %{adapter: adapter, longest_command: longest, prefix: prefix} = settings,
         template
       ) do
    most_seconds = div(longest, 1000)

    Wardrik.Tool.new!(
      name: prefix <> "run",
      description: describe_run(settings),
      schema: [
        work: @work,
        command: [type: :string, required: true, doc: "The shell command to run"],
        timeout_seconds: [
          type: :pos_integer,
          default: min(@command_seconds, most_seconds),
          doc: "How long it may run. It's stopped after that. The most is #{most_seconds}."
        ]
      ],
      run: fn args, context ->
        timeout = min(:timer.seconds(args.timeout_seconds), longest)
        run(args, context, adapter, template, timeout)
      end,
      annotations: [
        idempotent: true,
        open_world: true,
        labels: @outside,
        timeout: longest + @open_margin,
        resources: fn args -> [args["command"]] end
      ]
    )
  end

  defp write_tool(%{adapter: {module, opts}, prefix: prefix}, template) do
    Wardrik.Tool.new!(
      name: prefix <> "write",
      description: @write,
      schema: [
        work: @work,
        path: path_option(template, "The file's path"),
        content: [type: :string, required: true, doc: "The file's whole text"]
      ],
      run: fn args, context ->
        path = Path.absname(args.path, template.directory)
        computer = Computer.new(context, template, args.work)

        with :ok <- module.open(computer, opts),
             :ok <- module.write(computer.id, %File{path: path, content: args.content}, opts),
             do: {:ok, %{"path" => path, "bytes" => byte_size(args.content)}}
      end,
      annotations: [
        idempotent: true,
        timeout: @open_margin,
        resources: fn args -> [args["path"]] end
      ]
    )
  end

  defp view_tool(%{adapter: {module, opts}, prefix: prefix} = settings, template) do
    Wardrik.Tool.new!(
      name: prefix <> "view",
      description: describe_view(settings),
      schema: [work: @work, path: path_option(template, "The image's path")],
      run: fn args, context ->
        path = Path.absname(args.path, template.directory)
        computer = Computer.new(context, template, args.work)

        with :ok <- module.open(computer, opts),
             {:ok, output} <- module.run(computer.id, read_image(path), opts),
             {:ok, image} <- decode_image(output, path),
             do: {:ok, [image]}
      end,
      annotations: [
        read_only: true,
        labels: @outside,
        timeout: @open_margin,
        resources: fn args -> [args["path"]] end
      ]
    )
  end

  defp share_tools(%{storage: nil}, _template), do: []

  defp share_tools(%{adapter: adapter, storage: storage, prefix: prefix}, template) do
    [
      Wardrik.Tool.new!(
        name: prefix <> "share",
        description: @share,
        schema: [work: @work, path: path_option(template, "The file's path")],
        run: fn args, context ->
          {module, opts} = adapter
          path = Path.absname(args.path, template.directory)
          computer = Computer.new(context, template, args.work)

          with :ok <- module.open(computer, opts),
               do: Share.create(path, computer.id, adapter, storage)
        end,
        annotations: [
          idempotent: true,
          open_world: true,
          timeout: @open_margin,
          resources: fn args -> [args["path"]] end
        ]
      )
    ]
  end

  defp serve_tool(%{adapter: {module, opts}, prefix: prefix}, template) do
    Wardrik.Tool.new!(
      name: prefix <> "serve",
      description: describe_serve(prefix),
      schema: [
        work: @work,
        command: [
          type: :string,
          required: true,
          doc:
            "The shell command that starts the app and doesn't return, such as npm start. It starts in the same directory as other commands, so an app in a directory of its own needs a cd first."
        ],
        port: [type: {:in, 1..65_535}, required: true, doc: "The port the app answers HTTP on"],
        name: [
          type: :string,
          default: "app",
          doc: "A name for the app, with lowercase letters, digits and hyphens"
        ]
      ],
      run: fn args, context ->
        computer = Computer.new(context, template, args.work)

        with {:ok, service} <- build_service(args, template),
             :ok <- module.open(computer, opts),
             {:ok, url} <- module.serve(computer.id, service, opts),
             do: {:ok, %{"url" => url}}
      end,
      annotations: [
        idempotent: true,
        timeout: @open_margin,
        resources: fn args -> [args["command"]] end
      ]
    )
  end

  defp delete_tool(%{adapter: {module, opts}, prefix: prefix}, template) do
    Wardrik.Tool.new!(
      name: prefix <> "delete",
      description: @delete,
      schema: [work: @work],
      run: fn args, context ->
        computer = Computer.new(context, template, args.work)
        with :ok <- module.delete(computer.id, opts), do: {:ok, %{"deleted" => args.work}}
      end,
      annotations: [
        idempotent: true,
        destructive: true,
        resources: fn args -> [args["work"]] end
      ]
    )
  end

  defp describe_run(%{prefix: prefix, storage: storage}) do
    """
    Run a shell command in this work's computer, and get its exit status and output.

    Each piece of work has a Linux computer of its own. The first call with a new `work` name creates it. Its files, and anything you install, stay until you delete it. Use it to clone a repository, install dependencies, run tests, and use git.

    Commands start in the same directory each time, and a `cd` doesn't carry over to the next command. A command gets no input, so pass flags that skip questions, such as `-y`.

    To start an app that answers HTTP, use `#{prefix}serve`. To start another program that keeps running, such as a database, end its command with `&`. It stops if the computer restarts.

    To see a page, use these commands, which need Playwright. They run the steps you give, then say what they saved and which errors the page logged. `--help` lists the steps.
      wardrik-app-screenshot http://localhost:3000 page.png --click 'text=Log in'
      wardrik-app-record http://localhost:3000 page.gif --click 'text=Log in' --wait 500

    When you open a pull request, its description must show that the change works. Say what you ran, what you saw, and what you didn't test.#{describe_proof(prefix, storage)}
    """
  end

  defp describe_proof(_prefix, nil), do: ""

  defp describe_proof(prefix, _storage),
    do:
      " If people can see the change, such as on a page, the description must also show it: share a screenshot, or a `.gif` recording if it moves, with `#{prefix}share` before you open the pull request, and put the `markdown` it returns in the description. Describing a screenshot in words isn't enough."

  defp describe_view(%{storage: nil}), do: @view

  defp describe_view(%{prefix: prefix}),
    do: @view <> " To show it in a pull request, share it with `#{prefix}share`."

  defp describe_serve(prefix),
    do:
      "Start an app in this work's computer and keep it running, and get its URL. The app must answer HTTP on `port`, on all interfaces (0.0.0.0). It starts again if the computer restarts. Calling this again with the same `name` replaces it. Check that the app works with `#{prefix}run`, such as with `curl localhost:PORT`."

  defp path_option(template, doc),
    do: [
      type: :string,
      required: true,
      doc: "#{doc}, absolute or relative to #{template.directory}"
    ]

  defp run(args, %Context{step: {:tool_call, call}} = context, adapter, template, timeout) do
    {module, opts} = adapter
    computer = Computer.new(context, template, args.work)

    job = %Job{
      key: Computer.digest({call.id, args.command}),
      script: args.command,
      directory: template.directory,
      timeout: timeout
    }

    with {:ok, secrets} <- Secrets.fetch(context, template.secrets),
         :ok <- module.open(computer, opts) do
      %{job | env: secrets}
      |> Job.run(computer.id, adapter)
      |> Secrets.hide(secrets)
      |> answer(timeout)
    end
  end

  defp answer({:finished, %Output{status: status, text: text}}, _timeout),
    do: {:ok, %{"status" => status, "output" => text}}

  defp answer({:expired, text}, timeout) do
    {:error,
     "The command was stopped after #{div(timeout, 1000)} seconds. Give it a longer timeout_seconds, or start it in the background with &. It wrote:\n\n#{text}"}
  end

  defp answer({:lost, text}, _timeout) do
    {:error,
     "The computer restarted while the command ran, so it didn't finish. Check what it did before you run it again. It wrote:\n\n#{text}"}
  end

  defp answer({:error, message}, _timeout), do: {:error, message}

  defp read_image(path) do
    %Command{
      argv: Script.build_argv("image-read", [path, Integer.to_string(@largest_image)]),
      timeout: @view_timeout
    }
  end

  defp decode_image(%Output{status: 0, text: text}, path) do
    with {:ok, data} <- Base.decode64(text, ignore: :whitespace),
         {:ok, "image/" <> _kind = media_type} <- Media.detect_type(data) do
      {:ok, ContentPart.image(data, media_type)}
    else
      _other -> {:error, "#{path} isn't a PNG, JPEG, GIF or WebP image."}
    end
  end

  defp decode_image(%Output{text: text}, _path), do: {:error, text}

  defp build_service(args, template) do
    if args.name =~ @service_name do
      {:ok,
       %Service{
         name: args.name,
         argv: Command.shell(args.command),
         directory: template.directory,
         port: args.port
       }}
    else
      {:error,
       "The name #{args.name} has other characters than lowercase letters, digits and single hyphens."}
    end
  end
end
