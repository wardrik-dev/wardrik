defmodule Wardrik.MCP.Tool do
  @moduledoc false

  alias Wardrik.Context
  alias Wardrik.MCP.Connection
  alias Wardrik.MCP.Result
  alias Wardrik.MCP.Server
  alias Wardrik.Reason

  @hints [
    {"readOnlyHint", :read_only},
    {"destructiveHint", :destructive},
    {"idempotentHint", :idempotent},
    {"openWorldHint", :open_world}
  ]

  @margin :timer.seconds(1)
  @server_error -32_000

  @spec build_offered(Server.t(), [map()]) :: [Wardrik.Tool.t()]
  def build_offered(server, definitions) do
    definitions
    |> Enum.filter(fn definition -> Server.offers?(server, definition["name"]) end)
    |> Enum.map(&new(server, &1))
  end

  @spec new(Server.t(), map()) :: Wardrik.Tool.t()
  def new(%Server{} = server, %{"name" => name} = definition) do
    Wardrik.Tool.new!(
      name: "#{Server.prefix(server)}__#{name}",
      description: Map.get(definition, "description", name),
      schema: Map.get(definition, "inputSchema", %{"type" => "object"}),
      run: fn arguments, context -> call(server, name, arguments, context) end,
      annotations: annotations(server, name, hints(definition)),
      group: build_group(server)
    )
  end

  @doc "Returns the `connect` tool a server offers before anyone has connected with a credential."
  @spec connect(Server.t()) :: Wardrik.Tool.t()
  def connect(%Server{} = server) do
    tool =
      Wardrik.Tool.new!(
        name: "#{Server.prefix(server)}__connect",
        description:
          "Connects to #{server.name} as whoever you act for, signing in first if they must. You can call its tools once it's connected.",
        schema: %{"type" => "object", "properties" => %{}},
        run: fn _arguments, context -> handle_connect(server, context) end,
        annotations: [read_only: true, idempotent: true]
      )

    Wardrik.Tool.put_private(tool, __MODULE__, server.name)
  end

  @doc "Returns the name of the server that the `connect` tool `tool` connects to, or `nil`."
  @spec connects_to(Wardrik.Tool.t()) :: String.t() | nil
  def connects_to(tool), do: Wardrik.Tool.get_private(tool, __MODULE__)

  defp build_group(server) do
    server
    |> Server.prefix()
    |> Wardrik.Tool.Group.new()
  end

  defp annotations(server, name, hints) do
    [
      timeout: server.timeout + @margin,
      max_result_bytes: server.max_result_bytes,
      gated: Server.gated?(server, name, Keyword.get(hints, :read_only, false)),
      labels: Server.labels(server)
    ] ++ hints
  end

  defp hints(%{"annotations" => %{} = given}) do
    @hints
    |> Enum.flat_map(fn {hint, annotation} -> hint(given, hint, annotation) end)
    |> read_only_is_idempotent()
  end

  defp hints(_definition), do: []

  defp hint(given, hint, annotation) do
    case Map.fetch(given, hint) do
      {:ok, value} -> [{annotation, value == true}]
      :error -> []
    end
  end

  defp read_only_is_idempotent(annotations) do
    if annotations[:read_only],
      do: Keyword.put(annotations, :idempotent, true),
      else: annotations
  end

  defp call(server, name, arguments, context),
    do: call(server, name, arguments, context, :first)

  defp call(server, name, arguments, context, attempt) do
    case client(server, context) do
      {:ok, client} ->
        server
        |> handle_call(client, name, arguments)
        |> refuse(server, name, arguments, context, attempt)

      {:park, authorization} ->
        {:park, authorization}

      {:error, reason} ->
        raise Wardrik.MCP.UnavailableError,
              "The MCP server #{server.name} isn't connected: #{Reason.message(reason)}"
    end
  end

  defp refuse(called, %Server{credential_name: name} = server, tool, arguments, context, :first)
       when is_binary(name) do
    if Connection.refused?(called) do
      Connection.refuse(server, context)
      call(server, tool, arguments, context, :again)
    else
      handle_answer(server, called, context)
    end
  end

  defp refuse(called, server, _tool, _arguments, context, _attempt),
    do: handle_answer(server, called, context)

  defp handle_connect(server, context) do
    case Connection.open(server, context) do
      {:ok, _client} ->
        {:ok,
         "Connected to #{server.name}. If you don't see its tools yet, they come with the next turn."}

      {:park, authorization} ->
        {:park, authorization}

      {:error, reason} ->
        {:error, "#{server.name} didn't connect: #{Reason.message(reason)}"}
    end
  end

  defp client(%Server{credential_name: nil} = server, _context),
    do: {:ok, Connection.client(server, nil)}

  defp client(server, context), do: Connection.open(server, context)

  defp handle_answer(
         server,
         {:error, %Anubis.MCP.Error{code: @server_error} = error} = called,
         context
       ) do
    if Result.passing?(error),
      do:
        raise(
          Wardrik.MCP.UnavailableError,
          "The MCP server #{server.name} failed: #{Result.message(error)}"
        ),
      else: answer(server, called, context)
  end

  defp handle_answer(server, called, context), do: answer(server, called, context)

  defp answer(server, called, context) do
    {tag, output} = Result.answer(called)
    {tag, output, Context.measure(context, cost(server.cost, called))}
  end

  defp handle_call(server, client, name, arguments) do
    Anubis.Client.call_tool(client, name, arguments, timeout: server.timeout)
  catch
    :exit, _reason ->
      raise Wardrik.MCP.UnavailableError, "The MCP server #{server.name} isn't connected."
  end

  defp cost(nil, _called), do: %{}
  defp cost(fixed, {:ok, _response}) when is_list(fixed), do: Map.new(fixed)
  defp cost(cost, {:ok, response}) when is_function(cost, 1), do: cost.(response.result)
  defp cost(_cost, {:error, _reason}), do: %{}
end
