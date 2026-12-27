defmodule WardrikComputer.Test.Kube do
  @moduledoc false
  @behaviour K8s.Client.Provider

  @spec child_spec([]) :: Supervisor.child_spec()
  def child_spec([]), do: Registry.child_spec(keys: :duplicate, name: __MODULE__)

  @spec answer((tuple() -> term())) :: :ok
  def answer(handler) do
    {:ok, _owner} = Registry.register(__MODULE__, :handler, handler)
    :ok
  end

  @spec options() :: keyword()
  def options do
    [
      kubeconfig: Path.expand("kube/kubeconfig.yaml", __DIR__),
      conn_options: [
        http_provider: __MODULE__,
        discovery_driver: K8s.Discovery.Driver.File,
        discovery_opts: [config: Path.expand("kube/discovery.json", __DIR__)]
      ]
    ]
  end

  @impl true
  def request(method, uri, body, _headers, _opts) do
    decoded = if body in [nil, ""], do: nil, else: JSON.decode!(body)

    {method, uri.path, decoded}
    |> handle()
    |> to_answer()
  end

  @impl true
  def websocket_stream_to(uri, _headers, _opts, stream_to) do
    query =
      uri.query
      |> URI.query_decoder()
      |> Enum.to_list()

    argv = for {"command", part} <- query, do: part
    handler = find_handler()
    send(stream_to, {:open, true})

    {:ok,
     fn {:stdin, input} ->
       frames = handler.({:exec, uri.path, argv, input})
       for frame <- frames, do: send(stream_to, frame)
       send(stream_to, {:close, {1000, ""}})
     end}
  end

  @impl true
  def stream(_method, _uri, _body, _headers, _opts), do: refuse()
  @impl true
  def stream_to(_method, _uri, _body, _headers, _opts, _to), do: refuse()
  @impl true
  def websocket_request(_uri, _headers, _opts), do: refuse()
  @impl true
  def websocket_stream(_uri, _headers, _opts), do: refuse()

  defp refuse, do: {:error, %K8s.Client.HTTPError{message: "unsupported by the fake"}}

  defp handle(request), do: find_handler().(request)

  defp find_handler do
    pids = [self() | Process.get(:"$callers", [])]
    entries = Registry.lookup(__MODULE__, :handler)
    Enum.find_value(pids, fn pid -> Enum.find_value(entries, &match_entry(&1, pid)) end)
  end

  defp match_entry({pid, handler}, pid), do: handler
  defp match_entry(_entry, _pid), do: nil

  defp to_answer({:error, reason}) when is_binary(reason),
    do: {:error, %K8s.Client.APIError{reason: reason, message: "#{reason} from the fake"}}

  defp to_answer(answer), do: answer
end
