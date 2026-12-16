defmodule WardrikComputer.ShareTest do
  use ExUnit.Case, async: true

  alias Wardrik.Context
  alias Wardrik.Tool
  alias Wardrik.ToolCall
  alias WardrikComputer.Test.Local
  alias WardrikComputer.Upload

  @moduletag :tmp_dir
  @png <<0x89, "PNG\r\n", 0x1A, "\n", 1, 2, 3>>
  @mp4 <<0, 0, 0, 24, "ftypisom", 0, 0>>

  defmodule Folder do
    @behaviour WardrikComputer.Storage

    @impl true
    def create_upload(media, opts) do
      send(opts[:test], {:upload, media})

      {:ok,
       %Upload{
         url: "file://#{opts[:root]}/#{media.name}",
         headers: [{"content-type", media.type}, {"x-two", "words here"}],
         link: "https://media.test/#{media.name}",
         expires_at: opts[:expires_at]
       }}
    end

    @impl true
    def delete_expired(opts) do
      send(opts[:test], :expired)
      opts[:expired] || {:ok, 1}
    end

    @impl true
    def check(_opts), do: {:ok, "answers"}
  end

  defp start(context, opts \\ []) do
    name = Module.concat(__MODULE__, "T#{context.line}")
    root = context.tmp_dir
    directory = Path.join(root, "work")
    shared = Path.join(root, "shared")
    Enum.each([directory, shared], &File.mkdir_p!/1)
    plug = &Plug.Conn.send_resp(&1, opts[:status] || 200, "")

    storage = [
      root: shared,
      test: self(),
      expires_at: opts[:expires_at],
      req_options: [plug: plug]
    ]

    start_supervised!(
      {WardrikComputer,
       name: name,
       adapter: {Local, root: root, test: self(), list: fn -> {:ok, []} end},
       storage: {Folder, storage},
       sweep: opts[:sweep] || :infinity,
       unused: :infinity,
       templates: [app: [image: "node:24", directory: directory]]}
    )

    %{
      directory: directory,
      shared: shared,
      tools: WardrikComputer.tools(nil, name: name, template: :app)
    }
  end

  defp share(started, name, content) do
    started.directory
    |> Path.join(name)
    |> File.write!(content)

    call = %ToolCall{
      id: "call_1",
      name: "computer_share",
      arguments: %{"work" => "fix", "path" => name}
    }

    Tool.call(started.tools, call, Context.new(agent_id: "acme/a", step: {:tool_call, call}))
  end

  test "uploads an image from the computer, and returns Markdown that shows it", context do
    started = start(context)

    assert share(started, "it's-one.png", @png) ==
             {:ok,
              %{
                "url" => "https://media.test/it's-one.png",
                "markdown" => "![it's-one.png](https://media.test/it's-one.png)"
              }}

    assert_received {:upload, %{type: "image/png", bytes: 11}}

    assert started.shared
           |> Path.join("it's-one.png")
           |> File.read!() == @png
  end

  test "the Markdown says until when the file is available", context do
    started = start(context, expires_at: ~U[2027-01-04 09:30:00Z])

    assert {:ok, %{"markdown" => markdown}} = share(started, "one.png", @png)

    assert markdown ==
             "![one.png](https://media.test/one.png)\n\n*Available until January 4, 2027.*"
  end

  test "a video gets a link", context do
    started = start(context)

    assert {:ok, %{"markdown" => "[demo.mp4](https://media.test/demo.mp4)"}} =
             share(started, "demo.mp4", @mp4)
  end

  test "a file that isn't media isn't uploaded, whatever its name", context do
    started = start(context)
    assert {:error, message} = share(started, "page.png", "<html>")
    assert message =~ "page.png isn't a PNG, JPEG, GIF, WebP, MP4 or WebM file."
    refute_received {:upload, _media}
  end

  test "says when the link doesn't open for others", context do
    started = start(context, status: 401)
    assert {:error, message} = share(started, "one.png", @png)
    assert message =~ "https://media.test/one.png answers 401, so others can't open it."
  end

  test "agents are told to show their change, if they can share", context do
    started = start(context)
    told = Map.new(started.tools, &{&1.name, &1.description})
    assert told["computer_run"] =~ "with `computer_share` before you open the pull request"
    assert told["computer_view"] =~ "share it with `computer_share`"
  end

  test "each sweep deletes old files, even when computers are kept", context do
    start(context, sweep: 1)
    assert_receive :expired
    assert_receive :expired
  end
end
