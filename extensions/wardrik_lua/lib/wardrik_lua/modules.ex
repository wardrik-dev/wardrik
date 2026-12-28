defmodule WardrikLua.Modules do
  @moduledoc """
  Scripts from the run's `WardrikLua.Library`: the one `run_lua` runs by path, and the modules
  its code loads with `require`.

      local csv = require "lib.csv"   -- lib/csv.lua

    * A module name's dots are folders: `require "shared.runbooks.csv"` loads
      `shared/runbooks/csv.lua`.
    * Each module loads once per run. A later `require` of the same module returns what the
      module returned the first time.
    * The run carries the labels of each script it reads. Later tool calls see those labels, and
      `run_lua`'s answer carries them.
  """

  alias WardrikLua.Library.Request
  alias WardrikLua.Library.Script
  alias WardrikLua.Run
  alias WardrikLua.Sandbox

  @name ~r/\A[A-Za-z0-9_-]+(\.[A-Za-z0-9_-]+)*\z/

  @doc "Puts `require` in `lua`, loading modules from `run`'s library."
  @spec install(Lua.t(), Run.t()) :: Lua.t()
  def install(lua, %Run{} = run), do: Lua.set!(lua, [:require], &load(&1, &2, run))

  @doc "Returns the text of the script at `path` from `run`'s library, keeping its labels."
  @spec read(Run.t(), String.t()) :: {:ok, String.t()} | {:error, String.t()}
  def read(%Run{library: nil}, path),
    do: {:error, "run_lua reads no files here, so it can't read #{path}"}

  def read(%Run{library: {module, opts}} = run, path) do
    with {:ok, %Script{} = script} <-
           module.read(%Request{context: run.context, path: path}, opts),
         :ok <- Sandbox.check(script.text) do
      :ok = keep_labels(run, path, script.labels)
      {:ok, script.text}
    end
  end

  defp load([name], lua, run) when is_binary(name) do
    case :ets.lookup(run.table, {:module, name}) do
      [{_key, :loading}] -> {:error, "#{name} requires itself", lua}
      [{_key, value}] -> {[value], lua}
      [] -> load_new(name, lua, run)
    end
  end

  defp load(_args, lua, _run),
    do:
      {:error, ~s(require takes a module name. For example, require "lib.csv" loads lib/csv.lua.),
       lua}

  defp load_new(name, lua, run) do
    with {:ok, path} <- path(name),
         {:ok, text} <- read(run, path) do
      true = :ets.insert(run.table, {{:module, name}, :loading})
      {results, lua} = Lua.eval!(lua, text, decode: false, source: path)
      value = module_value(results)
      true = :ets.insert(run.table, {{:module, name}, value})
      {[value], lua}
    else
      {:error, message} -> {:error, message, lua}
    end
  end

  defp path(name) do
    if Regex.match?(@name, name),
      do: {:ok, String.replace(name, ".", "/") <> ".lua"},
      else:
        {:error, "#{name} isn't a module name, which is words joined by dots, such as lib.csv"}
  end

  # A module that returns nothing loads as `true`.
  defp module_value([]), do: true
  defp module_value([nil | _rest]), do: true
  defp module_value([value | _rest]), do: Lua.VM.Display.unwrap(value)

  defp keep_labels(_run, _path, []), do: :ok

  defp keep_labels(run, path, labels) do
    message =
      run
      |> Run.next_id()
      |> ReqLLM.Context.tool_result("run_lua", "Read #{path}.")

    metadata = Map.put(message.metadata, :labels, labels)
    Run.keep(run, %{message | metadata: metadata})
  end
end
