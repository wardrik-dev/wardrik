defmodule WardrikComputer.Sprites.Client do
  @moduledoc false

  alias WardrikComputer.File
  alias WardrikComputer.Unavailable

  @enforce_keys [:req, :prefix, :wait]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{req: Req.Request.t(), prefix: String.t(), wait: pos_integer()}
  @type failure() :: {:error, {code :: String.t(), message :: String.t()}}

  @version "2026-12-01"
  @operation_timeout :timer.minutes(10)
  @margin :timer.seconds(30)

  @spec new(String.t(), keyword()) :: t()
  def new(token, opts) do
    req =
      [
        base_url: opts[:base_url],
        auth: {:bearer, token},
        headers: %{"sprites-api-version" => @version},
        receive_timeout: @operation_timeout,
        retry: false
      ]
      |> Req.new()
      |> Req.merge(opts[:req_options])

    %__MODULE__{req: req, prefix: opts[:prefix], wait: opts[:wait]}
  end

  @spec get(t(), String.t(), keyword()) :: {:ok, map()} | failure()
  def get(client, path, params \\ []),
    do: request(client, method: :get, url: path, params: params)

  @spec post(t(), String.t(), map()) :: {:ok, map()} | failure()
  def post(client, path, body), do: request(client, method: :post, url: path, json: body)

  @spec delete(t(), String.t()) :: {:ok, term()} | failure()
  def delete(client, path), do: request(client, method: :delete, url: path)

  @doc "Posts an operation, and returns the events it answers with once it ends."
  @spec stream(t(), String.t(), map(), pos_integer()) :: {:ok, [map()]} | failure()
  def stream(client, path, body, timeout \\ @operation_timeout) do
    client
    |> request(method: :post, url: path, json: body, receive_timeout: timeout + @margin)
    |> read_events()
  end

  @doc "Puts a definition, and returns the events it answers with once it's applied."
  @spec put(t(), String.t(), map()) :: {:ok, [map()]} | failure()
  def put(client, path, body) do
    client
    |> request(method: :put, url: path, json: body)
    |> read_events()
  end

  @spec upload(t(), String.t(), File.t()) :: {:ok, map()} | failure()
  def upload(client, path, %File{} = file) do
    request(client,
      method: :put,
      url: path,
      params: [path: file.path],
      headers: %{"content-type" => "application/octet-stream"},
      body: file.content
    )
  end

  defp request(client, options) do
    case Req.request(client.req, options) do
      {:ok, %Req.Response{status: status, body: body}} when status in 200..299 ->
        {:ok, body}

      {:ok, %Req.Response{status: status, body: body}} ->
        body
        |> decode()
        |> read_failure(status)
        |> refuse(status)

      {:error, reason} ->
        raise Unavailable, "Sprites didn't answer: #{Exception.message(reason)}"
    end
  end

  defp refuse({_code, message}, 429), do: raise(Unavailable, "Sprites answered 429: #{message}")

  defp refuse({_code, message}, status) when status >= 500,
    do: raise(Unavailable, "Sprites answered #{status}: #{message}")

  defp refuse(failure, _status), do: {:error, failure}

  defp decode(body) when is_binary(body) do
    with {:ok, [event | _events]} <- decode_lines(body), do: event
  end

  defp decode(body), do: body

  defp decode_lines(body) do
    decoded =
      body
      |> String.split("\n", trim: true)
      |> Enum.map(&JSON.decode/1)

    if Enum.all?(decoded, &match?({:ok, %{}}, &1)),
      do: {:ok, Enum.map(decoded, fn {:ok, event} -> event end)},
      else: :error
  end

  defp read_events({:ok, body}) when is_binary(body) do
    case decode_lines(body) do
      {:ok, events} -> check_events(events)
      :error -> raise Unavailable, "Sprites ended its answer early."
    end
  end

  defp read_events({:ok, %{} = event}), do: check_events([event])
  defp read_events({:error, failure}), do: {:error, failure}

  defp check_events(events) do
    case Enum.find(events, & &1["error"]) do
      nil -> {:ok, events}
      event -> fail(event)
    end
  end

  defp fail(event) do
    case read_failure(event, 200) do
      {"fork_source_busy", message} -> raise Unavailable, message
      failure -> {:error, failure}
    end
  end

  defp read_failure(%{"error" => %{"code" => code, "message" => message}}, _status),
    do: {code, message}

  defp read_failure(%{"error" => message} = body, status) when is_binary(message),
    do: {body["code"] || name_status(status), message}

  defp read_failure(_body, status),
    do: {name_status(status), "Sprites answered #{status} without saying why."}

  defp name_status(404), do: "not_found"
  defp name_status(status), do: Integer.to_string(status)
end
