defmodule WardrikDaemon.Client do
  @moduledoc """
  Calls a daemon's HTTP API. The `wardrik` command uses it.

      client = %WardrikDaemon.Client{url: "http://127.0.0.1:4747", secret: secret}
      {:ok, answer} = WardrikDaemon.Client.run(client, "agents.list", %{})

  It takes every `WardrikProtocol` operation and the daemon's own. See `WardrikDaemon.HTTP`.
  """

  @enforce_keys [:url, :secret]
  defstruct [:url, :secret, req_options: [], explain: &__MODULE__.explain_silence/1]

  @typedoc """
  A daemon to call, at `url`. `explain` gets the URL when nothing answers there, and returns the
  error's message.
  """
  @type t() :: %__MODULE__{
          url: String.t(),
          secret: String.t(),
          req_options: keyword(),
          explain: (String.t() -> String.t())
        }

  @typedoc "Why an operation failed: the protocol's error type, and its message."
  @type error() :: {:error, String.t(), String.t()}

  @doc "Returns the message for a daemon that doesn't answer at `url`."
  @spec explain_silence(String.t()) :: String.t()
  def explain_silence(url),
    do: "Nothing answers at #{url}. Start the daemon with `wardrik start`."

  @doc "Runs the operation `id` with `input`. Returns its answer, or `nil` if it answers nothing."
  @spec run(t(), String.t(), map()) :: {:ok, map() | nil} | error()
  def run(client, id, input) do
    operation = operation(id)
    {path, rest} = path(operation, input)

    client
    |> request(operation.method, path, rest)
    |> Req.request()
    |> answer(client)
  end

  @doc """
  Sends `message`, one MCP message as JSON text, to the daemon's `/mcp`. Returns the daemon's
  answer as JSON text, or `nil` when the daemon answers nothing, such as for a notification.
  """
  @spec mcp(t(), String.t()) :: {:ok, String.t() | nil} | error()
  def mcp(client, message) do
    [
      method: :post,
      base_url: client.url,
      url: "/mcp",
      auth: {:bearer, client.secret},
      headers: [content_type: "application/json", accept: "application/json, text/event-stream"],
      body: message,
      decode_body: false,
      receive_timeout: :infinity,
      retry: false
    ]
    |> Req.new()
    |> Req.merge(client.req_options)
    |> Req.request()
    |> answer_mcp(client)
  end

  @doc """
  Opens operation `id`'s events as a stream. Read them with `next/2`. Nothing after it returns is missed.
  With `"after"` in `input`, it reads the events after that cursor.
  """
  @spec open(t(), String.t(), map()) :: {:ok, Req.Response.t()} | error()
  def open(client, id, input) do
    operation = operation(id)
    {path, rest} = path(operation, input)
    cursor = input["after"]

    client
    |> request("get", path, rest)
    |> Req.merge(headers: [accept: "text/event-stream"], into: :self, receive_timeout: :infinity)
    |> Req.request()
    |> handle_open(client, cursor)
  end

  @doc """
  Returns the next events on an opened stream. Waits at most `timeout`. Returns `:done` once the
  stream ends, and `{:error, :closed}` if the connection drops, for example when the daemon's node
  stops.
  """
  @spec next(Req.Response.t(), timeout()) ::
          {:ok, [map()], Req.Response.t()} | :done | :timeout | {:error, :closed}
  def next(response, timeout) do
    receive do
      message ->
        case Req.parse_message(response, message) do
          {:ok, chunks} -> chunk(response, chunks)
          {:error, _exception} -> {:error, :closed}
          :unknown -> next(response, timeout)
        end
    after
      timeout -> :timeout
    end
  end

  @doc """
  Returns the cursor of the last event read on an opened stream, to read on after it. Before an
  event is read, returns the cursor the stream was opened after, or `nil`.
  """
  @spec cursor(Req.Response.t()) :: String.t() | nil
  def cursor(response), do: Req.Response.get_private(response, :cursor)

  @doc """
  Reads `GET /v1/dump`, calling `write` with each part as it arrives. Returns `:ok` once the answer
  ends. It returns `"unavailable"` only if nothing answered, so `write` was never called then.
  """
  @spec dump(t(), (binary() -> term())) :: :ok | error()
  def dump(client, write), do: read_parts(client, "/v1/dump", write)

  @doc """
  Reads `GET /v1/owners/{owner}/data`, the export of what the deployment holds about the person
  `owner`, calling `write` with each part as it arrives. Returns `:ok` once the answer ends.
  """
  @spec export_data(t(), String.t(), (binary() -> term())) :: :ok | error()
  def export_data(client, owner, write) do
    encoded = URI.encode_www_form(owner)
    read_parts(client, "/v1/owners/#{encoded}/data", write)
  end

  defp read_parts(client, path, write) do
    opened =
      client
      |> request("get", path, %{})
      |> Req.merge(into: :self, receive_timeout: :infinity)
      |> Req.request()

    with {:ok, response} <- handle_open(opened, client, nil), do: write_parts(response, write)
  end

  defp write_parts(response, write) do
    receive do
      message ->
        response
        |> Req.parse_message(message)
        |> write_part(response, write)
    end
  end

  defp write_part({:ok, chunks}, response, write) do
    for {:data, data} <- chunks, do: write.(data)
    if :done in chunks, do: :ok, else: write_parts(response, write)
  end

  defp write_part(:unknown, response, write), do: write_parts(response, write)

  defp write_part({:error, _exception}, _response, _write),
    do: {:error, "internal", "The connection to the daemon ended before the answer did."}

  @doc "Stops reading an opened stream."
  @spec close(Req.Response.t()) :: :ok
  def close(response) do
    _cancelled = Req.cancel_async_response(response)
    :ok
  end

  defp operation(id), do: WardrikDaemon.HTTP.operation(id) || WardrikProtocol.operation(id)

  defp request(client, method, path, input) do
    [
      method: String.to_existing_atom(method),
      base_url: client.url,
      url: path,
      auth: {:bearer, client.secret},
      retry: false
    ]
    |> Keyword.merge(body(method, input))
    |> Req.new()
    |> Req.merge(client.req_options)
  end

  defp body(method, input) when method in ["get", "delete"], do: [params: query(input)]
  defp body(_method, input), do: [json: input]

  defp query(input) do
    Enum.flat_map(input, fn
      {key, values} when is_list(values) -> Enum.map(values, &{key, &1})
      {key, value} -> [{key, value}]
    end)
  end

  # An operation on a conversation goes to its conversation's route, where it has one.
  defp path(operation, input) do
    template = template(operation, input)
    in_path = for [_whole, name] <- Regex.scan(~r/\{(\w+)\}/, template), do: name

    path =
      Enum.reduce(in_path, template, fn name, path ->
        String.replace(path, "{#{name}}", segment(input[name]))
      end)

    {path, Map.drop(input, in_path)}
  end

  defp template(%{conversation: route}, %{"conversation" => _conversation}) when is_binary(route),
    do: route

  defp template(%{path: path}, _input), do: path

  defp segment(value) do
    value
    |> to_string()
    |> URI.encode(&URI.char_unreserved?/1)
  end

  defp answer({:ok, %Req.Response{status: status, body: body}}, _client)
       when status in 200..299,
       do: {:ok, if(body == "", do: nil, else: body)}

  defp answer(
         {:ok, %Req.Response{body: %{"error" => %{"type" => type, "message" => message}}}},
         _client
       ),
       do: {:error, type, message}

  defp answer({:ok, %Req.Response{status: status}}, _client),
    do: {:error, "internal", "The daemon answered #{status}."}

  defp answer({:error, _reason}, client), do: unreachable(client)

  defp answer_mcp({:ok, %Req.Response{status: 202}}, _client), do: {:ok, nil}

  defp answer_mcp({:ok, %Req.Response{status: status, body: body}}, _client)
       when status in [200, 400],
       do: {:ok, body}

  defp answer_mcp({:ok, %Req.Response{body: body} = response}, client) do
    decoded = decode(body)
    answer({:ok, %{response | body: decoded}}, client)
  end

  defp answer_mcp({:error, _reason}, client), do: unreachable(client)

  defp handle_open({:ok, %Req.Response{status: 200} = response}, _client, cursor) do
    response =
      response
      |> Req.Response.put_private(:sse, "")
      |> Req.Response.put_private(:cursor, cursor)

    {:ok, response}
  end

  defp handle_open({:ok, %Req.Response{} = response}, client, _cursor) do
    body = read_body(response, "")
    answer({:ok, %{response | body: decode(body)}}, client)
  end

  defp handle_open(other, client, _cursor), do: answer(other, client)

  defp read_body(response, body) do
    receive do
      message ->
        response
        |> Req.parse_message(message)
        |> join_body(response, body)
    after
      5_000 -> body
    end
  end

  defp join_body({:ok, chunks}, response, body) do
    body = for {:data, data} <- chunks, into: body, do: data
    if :done in chunks, do: body, else: read_body(response, body)
  end

  defp join_body(:unknown, response, body), do: read_body(response, body)
  defp join_body({:error, _exception}, _response, body), do: body

  defp decode(body) do
    case JSON.decode(body) do
      {:ok, decoded} -> decoded
      {:error, _not_json} -> body
    end
  end

  defp unreachable(client), do: {:error, "unavailable", client.explain.(client.url)}

  defp chunk(response, chunks) do
    if :done in chunks do
      :done
    else
      data = for {:data, data} <- chunks, into: Req.Response.get_private(response, :sse), do: data
      {frames, rest} = frames(data)
      previous = cursor(response)
      latest = last_id(frames, previous)

      response =
        response
        |> Req.Response.put_private(:sse, rest)
        |> Req.Response.put_private(:cursor, latest)

      {:ok, Enum.flat_map(frames, &event/1), response}
    end
  end

  defp frames(buffer) do
    parts = String.split(buffer, "\n\n")
    {Enum.drop(parts, -1), List.last(parts)}
  end

  defp last_id(frames, cursor) do
    frames
    |> Enum.flat_map(&String.split(&1, "\n"))
    |> Enum.flat_map(fn
      "id: " <> id -> [id]
      _line -> []
    end)
    |> List.last(cursor)
  end

  defp event(frame) do
    data = for "data: " <> line <- String.split(frame, "\n"), into: "", do: line

    case JSON.decode(data) do
      {:ok, event} -> [event]
      {:error, _not_json} -> []
    end
  end
end
