defmodule WardrikRest do
  @moduledoc """
  Tools for agents from an HTTP API's description: one tool per operation, with the API's own
  sign-in and keys.

      {:ok, analytics} =
        WardrikRest.API.load(
          {WardrikRest.Discovery,
           url: "https://analyticsdata.googleapis.com/$discovery/rest?version=v1beta"},
          name: "ga4",
          base_url: "https://analyticsdata.googleapis.com/",
          auth: %{"oauth2" => {:credential, "google"}},
          only: ["properties_runReport", "properties_getMetadata"],
          read_only: ["properties_runReport"]
        )

      children = [{MyApp.AgentRuntime, capabilities: [ga4: {WardrikRest, apis: [analytics]}]}]

      Wardrik.Agent.define(scope, "agt_marketing",
        model: "anthropic:claude-haiku-4-5",
        tools: ["ga4"]
      )

  If you use `WardrikCore` without Wardrik, put the same entry in the agent's `:capabilities`,
  and set the agent's `:credentials`.

    * Each tool is named `<api>__<operation>`, such as `ga4__properties_runReport`, and takes the
      operation's path, query and body arguments.
    * `GET`s and the operations given as `:read_only` are read-only; the rest need a person's
      approval unless the policy allows them.
    * The tools of an API are a group, with the API's name. If the agent has `Wardrik.ToolGroups`, it
      opens the ones it needs. Wardrik's agents have it.
    * Answers are labelled `"outside"` unless the API is `:trusted`.
    * A tool whose schema is over the API's `:max_schema_bytes` names its deeper types instead
      of listing their fields, and `<api>__describe` gives them.

  Descriptions are read by a `WardrikRest.Reader`. See `WardrikRest.Discovery` and
  `WardrikRest.API`.
  """

  @behaviour Wardrik.Capability

  alias WardrikRest.API
  alias WardrikRest.Call

  @margin 1_000

  @impl Wardrik.Capability
  def tools(_context, opts) do
    opts
    |> Keyword.fetch!(:apis)
    |> Enum.flat_map(fn api ->
      Enum.map(api.operations, &tool(api, &1)) ++ describing(api)
    end)
  end

  @doc "Returns the tool for `operation` of `api`."
  @spec tool(API.t(), WardrikRest.Operation.t()) :: Wardrik.Tool.t()
  def tool(%API{} = api, operation) do
    annotations = API.annotations(api, operation)

    caller = API.drop_description(api)

    Wardrik.Tool.new!(
      name: API.tool_name(api.name, operation),
      group: build_group(api),
      description: operation.description,
      schema: Map.fetch!(api.schemas, operation.name),
      run: fn args, context -> Call.run(caller, operation, args, context) end,
      annotations:
        annotations ++
          [
            open_world: true,
            gated: not annotations[:read_only],
            timeout: api.timeout + @margin,
            labels: if(api.trusted, do: [], else: ["outside"])
          ]
    )
  end

  defp build_group(api), do: Wardrik.Tool.Group.new(api.name, summary: api.summary)

  defp describing(%API{described: []}), do: []

  defp describing(%API{described: [example | _more]} = api) do
    [
      Wardrik.Tool.new!(
        name: API.describe(api),
        group: build_group(api),
        description:
          "Gives the fields of a type that #{api.name}'s tools name without listing its fields, such as the type #{example}.",
        schema: %{
          "type" => "object",
          "properties" => %{
            "type" => %{"type" => "string", "description" => "A type name, such as #{example}."}
          },
          "required" => ["type"]
        },
        run: fn %{"type" => type}, _context -> describe(api, type) end,
        annotations: [read_only: true, idempotent: true, gated: false, timeout: @margin]
      )
    ]
  end

  defp describe(api, type) do
    tools =
      Map.new(api.operations, fn operation ->
        properties = Map.new(operation.parameters, &{&1.name, &1.schema})
        {API.tool_name(api.name, operation), %{"type" => "object", "properties" => properties}}
      end)

    case WardrikRest.Schema.describe(api.types, tools, type, API.describe(api)) do
      {:ok, schema} ->
        {:ok, schema}

      :error ->
        {:error,
         "#{api.name} has no type #{type}. Its tools name #{Enum.join(Enum.take(api.described, 20), ", ")}."}
    end
  end
end
