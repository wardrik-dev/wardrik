defmodule WardrikDaemon.LuaLibrary do
  @moduledoc """
  Gives `run_lua` the agent's files, so it runs scripts by path and loads modules with `require`.

  Reads through `Wardrik.Workspace.read/2`: the agent's own files and the trees shared with it,
  with each file's labels. An agent without the file tools has no scripts.
  """

  @behaviour WardrikLua.Library

  alias WardrikLua.Library.Request
  alias WardrikLua.Library.Script

  @impl WardrikLua.Library
  def read(%Request{context: context, path: path}, _opts) do
    with {:ok, file} <- Wardrik.Workspace.read(context, path) do
      labels = Wardrik.Workspace.File.labels(file)
      {:ok, %Script{text: file.content, labels: labels}}
    end
  end
end
