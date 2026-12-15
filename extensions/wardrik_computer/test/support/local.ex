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
    own = %{"HOME" => home(id, opts), "PATH" => System.get_env("PATH")}

    env =
      for {name, value} <- Map.merge(command.env, own), do: name <> "=" <> value

    {text, status} = System.cmd("env", ["-i" | env] ++ command.argv, stderr_to_stdout: true)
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
