defmodule WardrikComputer.DevcontainerTest do
  use ExUnit.Case, async: true

  alias WardrikComputer.Devcontainer
  alias WardrikComputer.Template

  test "reads the image and the post-create commands, with comments and trailing commas" do
    text = """
    // Made by an editor.
    {
      "name": "app",
      /* The image the team uses. */
      "image": "mcr.microsoft.com/devcontainers/typescript-node:1-22-bookworm",
      "features": {"ghcr.io/devcontainers/features/github-cli:1": {}},
      "postCreateCommand": "npm install -g pnpm // not a comment",
    }
    """

    assert {:ok, opts} = Devcontainer.read(text)
    assert opts[:image] == "mcr.microsoft.com/devcontainers/typescript-node:1-22-bookworm"
    assert opts[:setup] == ["npm install -g pnpm // not a comment"]
    assert %Template{} = Template.new!(:app, opts)
  end

  test "a list is one command, and an object's values are commands in order" do
    list = ~s({"image": "node:24", "postCreateCommand": ["echo", "it's here"]})

    assert {:ok, [image: "node:24", setup: [command]]} = Devcontainer.read(list)
    assert command == ~S('echo' 'it'\''s here')

    object =
      ~s({"image": "node:24", "postCreateCommand": {"b": "corepack enable", "a": ["pip", "install", "uv"],}})

    assert {:ok, opts} = Devcontainer.read(object)
    assert opts[:setup] == ["corepack enable", "'pip' 'install' 'uv'"]

    assert Devcontainer.read(~s({"image": "node:24"})) == {:ok, [image: "node:24", setup: []]}
  end

  test "says what's wrong with a file it can't use" do
    assert {:error, "devcontainer.json names no image." <> _push} =
             Devcontainer.read(~s({"build": {"dockerfile": "Dockerfile"}}))

    assert Devcontainer.read("{") == {:error, "devcontainer.json isn't valid JSON."}
    assert Devcontainer.read("[]") == {:error, "devcontainer.json must hold one object."}

    assert {:error, "devcontainer.json's postCreateCommand must be" <> _kinds} =
             Devcontainer.read(~s({"image": "node:24", "postCreateCommand": 3}))
  end
end
