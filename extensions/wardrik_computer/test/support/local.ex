defmodule WardrikComputer.Test.Local do
  @moduledoc false
  @behaviour WardrikComputer.Adapter

  alias WardrikComputer.Output

  @impl true
  def open(computer, opts) do
    computer.id
    |> home(opts)
    |> File.mkdir_p!()
  end

  @impl true
  def run(id, command, opts) do
    [program | args] = command.argv
    env = Map.put(command.env, "HOME", home(id, opts))
    {text, status} = System.cmd(program, args, env: env, stderr_to_stdout: true)
    send(opts[:test], {:ran, command})
    {:ok, %Output{status: status, text: text}}
  end

  @impl true
  def write(_id, file, _opts) do
    file.path
    |> Path.dirname()
    |> File.mkdir_p!()

    File.write!(file.path, file.content)
  end

  @impl true
  def serve(id, service, opts) do
    send(opts[:test], {:served, id, service})
    {:ok, "https://#{service.name}.test"}
  end

  @impl true
  def delete(id, opts) do
    send(opts[:test], {:deleted, id})
    :ok
  end

  @impl true
  def list(opts), do: opts[:list].()

  defp home(id, opts), do: Path.join([opts[:root], "home", id])
end
