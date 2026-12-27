defmodule WardrikComputer.Kubernetes.Exec do
  @moduledoc """
  Runs a command in a pod's container through the Kubernetes API's `exec`, over a websocket with
  the `v4.channel.k8s.io` subprotocol, and returns its exit status and output.

  The input is sent as text on standard input, so it never appears in the request's URL, where the
  cluster's audit log would keep it. Kubernetes gives the exit status in a `Status` on the error
  channel.
  """

  alias WardrikComputer.Output
  alias WardrikComputer.Unavailable

  @enforce_keys [:conn, :namespace, :pod, :container]
  defstruct [:conn, :namespace, :pod, :container]

  @typedoc "The container that a command runs in, and the connection to its cluster."
  @type t() :: %__MODULE__{
          conn: K8s.Conn.t(),
          namespace: String.t(),
          pod: String.t(),
          container: String.t()
        }

  @protocol "v4.channel.k8s.io"
  @margin 30_000

  @doc """
  Runs `argv` in the container, sends `input` on its standard input, and waits up to `timeout`
  milliseconds, with a margin, for it to end.
  """
  @spec run(t(), [String.t()], String.t(), timeout: pos_integer()) ::
          {:ok, Output.t()} | {:error, String.t()}
  def run(%__MODULE__{} = target, argv, input, opts) do
    timeout = Keyword.fetch!(opts, :timeout)
    task = Task.async(fn -> stream(target, argv, input) end)

    case Task.yield(task, timeout + @margin) || Task.shutdown(task, :brutal_kill) do
      {:ok, result} -> raise_unavailable(result)
      _timeout -> {:error, "The command didn't end within #{div(timeout, 1000)} seconds."}
    end
  end

  defp raise_unavailable({:unavailable, message}), do: raise(Unavailable, message)
  defp raise_unavailable(result), do: result

  defp stream(target, argv, input) do
    operation =
      K8s.Client.connect("v1", "pods/exec", [namespace: target.namespace, name: target.pod],
        command: argv,
        container: target.container,
        stdin: true,
        stdout: true,
        stderr: true,
        tty: false
      )

    operation = %{operation | header_params: ["Sec-WebSocket-Protocol": @protocol]}

    case K8s.Client.stream_to(target.conn, operation, self()) do
      {:ok, send_input} -> send_and_collect(send_input, input)
      {:error, error} -> {:unavailable, "The cluster refused the command: #{inspect(error)}"}
    end
  end

  defp send_and_collect(send_input, input) do
    send_input.({:stdin, input})
    collect([], nil)
  end

  defp collect(output, status) do
    receive do
      {:stdout, data} -> collect([output | data], status)
      {:stderr, data} -> collect([output | data], status)
      {:error, data} -> collect(output, [status || "" | data])
      {:close, _reason} -> finish(output, status)
      {:open, _open} -> collect(output, status)
    end
  end

  defp finish(_output, nil), do: {:unavailable, "The cluster ended the command's answer early."}

  defp finish(output, status) do
    text = IO.iodata_to_binary(output)

    status
    |> IO.iodata_to_binary()
    |> JSON.decode()
    |> read_status(text)
  end

  defp read_status({:ok, %{"status" => "Success"}}, text),
    do: {:ok, %Output{status: 0, text: text}}

  defp read_status({:ok, %{"details" => %{"causes" => causes}} = status}, text) do
    case Enum.find(causes, &(&1["reason"] == "ExitCode")) do
      %{"message" => code} -> {:ok, %Output{status: String.to_integer(code), text: text}}
      nil -> {:error, status["message"]}
    end
  end

  defp read_status({:ok, %{"message" => message}}, _text), do: {:error, message}
  defp read_status(_unreadable, _text), do: {:unavailable, "The cluster's answer can't be read."}
end
