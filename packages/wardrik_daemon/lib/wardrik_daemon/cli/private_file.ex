defmodule WardrikDaemon.CLI.PrivateFile do
  @moduledoc false

  @doc """
  Opens a new file at `path` that only its owner can read, for writing. Returns the file, or a
  message that says why it can't be written.
  """
  @spec open_new(Path.t()) :: {:ok, File.io_device()} | {:error, String.t()}
  def open_new(path) do
    with {:ok, file} <- File.open(path, [:write, :delayed_write]),
         :ok <- File.chmod(path, 0o600) do
      {:ok, file}
    else
      {:error, reason} -> {:error, "#{path} can't be written: #{:file.format_error(reason)}."}
    end
  end
end
