defmodule WardrikComputer.ToolsTest do
  use ExUnit.Case, async: true

  alias ReqLLM.Message.ContentPart
  alias Wardrik.Context
  alias Wardrik.Tool
  alias Wardrik.ToolCall
  alias WardrikComputer.Test.Local

  @moduletag :tmp_dir
  @png <<0x89, "PNG\r\n", 0x1A, "\n", 1, 2, 3>>

  setup %{tmp_dir: root} = context do
    name = Module.concat(__MODULE__, "T#{context.line}")
    directory = Path.join(root, "work")

    start_supervised!(
      {WardrikComputer,
       name: name,
       adapter: {Local, root: root, test: self()},
       longest_command: 20_000,
       sweep: :infinity,
       templates: [app: [image: "node:24", directory: directory]]}
    )

    %{directory: directory, tools: WardrikComputer.tools(nil, name: name, template: :app)}
  end

  defp call(context, name, args, opts \\ []) do
    call = %ToolCall{id: opts[:id] || "call_1", name: name, arguments: args}

    turn =
      Context.new(
        agent_id: "acme/builder",
        conversation: opts[:conversation],
        step: {:tool_call, call}
      )

    Tool.call(context.tools, call, turn)
  end

  defp run(context, command, opts \\ []),
    do: call(context, "computer_run", %{"work" => "fix login", "command" => command}, opts)

  defp put_file(context, name, content) do
    context.directory
    |> Path.join(name)
    |> File.write!(content)
  end

  test "runs a command, and a failure is an answer", context do
    assert run(context, "echo hi; exit 2") == {:ok, %{"status" => 2, "output" => "hi\n"}}
  end

  test "a repeated call gets the same command's result, and a new call runs again", context do
    assert {:ok, %{"output" => "1\n"}} = run(context, "echo x >> log; wc -l < log")
    assert {:ok, %{"output" => "1\n"}} = run(context, "echo x >> log; wc -l < log")
    assert {:ok, %{"output" => "2\n"}} = run(context, "echo x >> log; wc -l < log", id: "call_2")
  end

  test "each conversation and work has a computer of its own", context do
    assert {:ok, %{"output" => one}} = run(context, "echo $HOME")
    assert {:ok, %{"output" => two}} = run(context, "echo $HOME", conversation: "thread")

    assert {:ok, %{"output" => three}} =
             call(context, "computer_run", %{"work" => "!!", "command" => "echo $HOME"})

    assert Enum.uniq([one, two, three]) == [one, two, three]
    assert Path.basename(one) =~ ~r/\Afix-login-[0-9a-f]{16}\n\z/
    assert Path.basename(three) =~ ~r/\Awork-[0-9a-f]{16}\n\z/
  end

  test "a prefix names the tools, and they name each other by it", context do
    computers = Module.concat(__MODULE__, "T#{context.line}")
    tools = WardrikComputer.tools(nil, name: computers, template: :app, prefix: "app__")

    assert Enum.map(tools, & &1.name) == ~w(app__run app__write app__view app__serve app__delete)
    refute Enum.any?(tools, &(&1.description =~ "computer_"))
    assert hd(tools).description =~ "`app__serve`"
    refute Enum.any?(tools, &(&1.description =~ "share"))
  end

  test "takes a template that the app didn't start with", context do
    computers = Module.concat(__MODULE__, "T#{context.line}")
    saved = Path.join(context.tmp_dir, "saved")
    template = WardrikComputer.Template.new!("api", image: "node:24", directory: saved)
    tools = WardrikComputer.build_tools(computers, template, prefix: "api__")

    args = %{"work" => "fix", "command" => "pwd"}

    assert call(%{context | tools: tools}, "api__run", args) ==
             {:ok, %{"status" => 0, "output" => saved <> "\n"}}
  end

  test "stops a command at timeout_seconds, and says what to do", context do
    args = %{"work" => "w", "command" => "echo begun; tail -f /dev/null", "timeout_seconds" => 1}
    assert {:error, message} = call(context, "computer_run", args)
    assert message =~ "stopped after 1 seconds"
    assert message =~ "begun"
  end

  test "says when the computer restarted under a command", context do
    assert {:error, "The computer restarted" <> _rest} = run(context, "kill -9 $PPID")
  end

  test "writes a file under the template's directory, or at an absolute path", context do
    args = %{"work" => "w", "path" => "src/a.txt", "content" => "héllo"}
    path = Path.join(context.directory, "src/a.txt")
    assert call(context, "computer_write", args) == {:ok, %{"path" => path, "bytes" => 6}}
    assert File.read!(path) == "héllo"

    other = Path.join(context.tmp_dir, "b.txt")
    assert {:ok, %{"path" => ^other}} = call(context, "computer_write", %{args | "path" => other})
  end

  describe "computer_view" do
    setup context do
      File.mkdir_p!(context.directory)
      %{view: &call(context, "computer_view", %{"work" => "w", "path" => &1})}
    end

    test "shows each kind of image a model reads", context do
      images = [
        {"image/png", @png},
        {"image/jpeg", <<0xFF, 0xD8, 0xFF, 1>>},
        {"image/gif", "GIF89a"},
        {"image/webp", "RIFF" <> <<4::32>> <> "WEBPx"}
      ]

      for {media_type, data} <- images do
        put_file(context, "shot", data)
        assert context.view.("shot") == {:ok, [ContentPart.image(data, media_type)]}
      end
    end

    test "refuses what isn't an image, is too large or isn't there", context do
      put_file(context, "page.html", "<html>")
      assert {:error, message} = context.view.("page.html")
      assert message =~ "page.html isn't a PNG, JPEG, GIF or WebP image."

      put_file(context, "big.png", [@png, :binary.copy("x", 2_000_000)])
      assert {:error, message} = context.view.("big.png")
      assert message =~ "The most is 2000000."

      assert {:error, message} = context.view.("none.png")
      assert message =~ "none.png"
    end
  end

  test "serves an app with the shell, and returns its URL", context do
    args = %{"work" => "w", "command" => "npm start", "port" => 3000}
    assert call(context, "computer_serve", args) == {:ok, %{"url" => "https://app.test"}}
    assert_received {:served, "w-" <> _digest, service}
    assert %{port: 3000, directory: directory} = service
    assert directory == context.directory
    assert List.last(service.argv) == "npm start"

    assert {:error, "The name My App has" <> _rest} =
             call(context, "computer_serve", Map.put(args, "name", "My App"))
  end

  test "deletes the work's computer", context do
    assert {:ok, %{"deleted" => "w"}} = call(context, "computer_delete", %{"work" => "w"})
    assert_received {:deleted, "w-" <> _digest}
  end

  test "policy sees what each call acts on, and what can't be undone", context do
    args = %{"command" => "git push", "path" => "a", "work" => "w"}

    seen =
      for tool <- context.tools do
        resources = Tool.annotation(tool, :resources)
        {tool.name, resources.(args), Tool.annotation(tool, :destructive, false)}
      end

    assert seen == [
             {"computer_run", ["git push"], false},
             {"computer_write", ["a"], false},
             {"computer_view", ["a"], false},
             {"computer_serve", ["git push"], false},
             {"computer_delete", ["w"], true}
           ]

    assert Enum.all?(context.tools, &Tool.repeatable?/1)
  end
end
