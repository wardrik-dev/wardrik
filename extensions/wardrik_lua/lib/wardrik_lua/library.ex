defmodule WardrikLua.Library do
  @moduledoc """
  Where `run_lua` finds the scripts it runs by path and the modules it loads with `require`.

      capabilities: [run_lua: {WardrikLua, library: {MyApp.LuaLibrary, []}}]

  `read/2` gets the turn's context and the path the code named, such as `"skills/triage.lua"`.
  It returns the script's text and the file's labels, such as `"outside"`. A file gets its labels
  from what its writer had read. The run carries the labels, so policy decides the script's tool
  calls as if the agent had read that content itself.

  With `Wardrik`, read the agent's files with `Wardrik.Workspace.read/2`:

      defmodule MyApp.LuaLibrary do
        @behaviour WardrikLua.Library

        @impl true
        def read(%WardrikLua.Library.Request{context: context, path: path}, _opts) do
          with {:ok, file} <- Wardrik.Workspace.read(context, path) do
            labels = Wardrik.Workspace.File.labels(file)
            {:ok, %WardrikLua.Library.Script{text: file.content, labels: labels}}
          end
        end
      end
  """

  alias WardrikLua.Library.Request
  alias WardrikLua.Library.Script

  @doc "Returns the script at the request's path, or `{:error, message}` to raise in Lua."
  @callback read(Request.t(), opts :: term()) :: {:ok, Script.t()} | {:error, String.t()}
end
