defmodule WardrikProtocol do
  @moduledoc """
  Describes Wardrik's HTTP API and its events as data: the route of each operation, and the JSON
  Schema of each event. Use it to write a client in another language, or to check events that
  another program sends you.

  An Elixir app doesn't need it to use agents. Call functions such as `Wardrik.Agent.ask/4`
  instead: see [Your first agent](https://hexdocs.pm/wardrik/getting-started.html). Operations are
  described as OpenAPI, and events as CloudEvents.
  [Operations](https://hexdocs.pm/wardrik/operations.html) and
  [Events](https://hexdocs.pm/wardrik/events.html) introduce them.

      schema = JSV.build!(WardrikProtocol.schema("run.started"))
      {:ok, _data} = JSV.validate(event["data"], schema)

      %{method: "post", path: "/v1/agents/{agent}/messages"} = WardrikProtocol.operation("agent.ask")
  """

  alias WardrikProtocol.Inline
  alias WardrikProtocol.Operations

  @dir Application.app_dir(:wardrik_protocol, "priv/v1")
  @files @dir
         |> Path.join("*.json")
         |> Path.wildcard()
         |> Enum.sort()
  @names @files
         |> Enum.map(&Path.basename(&1, ".json"))
         |> List.delete("openapi")
  @events Enum.filter(@names, &String.contains?(&1, "."))
  @document Operations.document(@dir)
  @operations Operations.build(@document)

  @typedoc """
  An operation from `openapi.json`.

    * `:id` - its `operationId`, such as `"agent.ask"`.
    * `:summary` and `:description` - what it does.
    * `:method` and `:path` - its HTTP route.
    * `:conversation` - its route for one of the agent's conversations, or `nil`.
    * `:action` - what the caller must be allowed to do.
    * `:effect` - `"read"`, `"change"` or `"destructive"`.
    * `:subject` - what it acts on: `"agent"`, `"agents"`, `"deployment"`, `"hook"`,
      `"channel"`, or what an owner holds, such as `"secret"`. An owner's is authorized on
      `{:secret, owner}`, with the caller's name for the owner.
    * `:parameters` - which input fields go in the HTTP path or query.
    * `:input` - one schema for its parameters and body together. A hook's or channel's body is
      the request as it came, so its input is its `x-wardrik-input`.
    * `:status` - the HTTP status it returns on success.
    * `:output` - its output schema, or `nil`. A channel's is its `x-wardrik-output`.
    * `:stream` - `true` if it can stream events.
  """
  @type operation() :: %{
          id: String.t(),
          summary: String.t(),
          description: String.t() | nil,
          method: String.t(),
          path: String.t(),
          conversation: String.t() | nil,
          action: String.t(),
          effect: String.t(),
          subject: String.t(),
          parameters: [%{name: String.t(), in: String.t()}],
          input: map(),
          status: pos_integer(),
          output: map() | nil,
          stream: boolean()
        }

  for file <- @files, do: @external_resource(file)

  @doc "Returns the directory of the schema files."
  @spec dir() :: Path.t()
  def dir, do: @dir

  @doc "Lists every event type, such as `wardrik.run.started`."
  @spec types() :: [String.t()]
  def types, do: Enum.map(@events, &("wardrik." <> &1))

  @doc """
  Returns the `dataschema` for an event type.

      WardrikProtocol.dataschema("wardrik.run.started")
      #=> "urn:wardrik:schema:v1:run.started"

  Raises for an unknown type.
  """
  @spec dataschema(String.t()) :: String.t()
  def dataschema("wardrik." <> name) when name in @events, do: "urn:wardrik:schema:v1:" <> name

  @doc """
  Returns `true` if events of the type are sent as they happen and never stored. A host's own
  type, such as `"my_app.refund.issued"`, is always stored.
  """
  @spec live?(String.t()) :: boolean()
  def live?("wardrik." <> name) when name in @events do
    name
    |> schema()
    |> Map.get("x-wardrik-live", false)
  end

  def live?(_host_type), do: false

  @doc """
  Returns the schema `name`, such as `"run.started"` or `"cloudevent"`, with every `$ref` inlined.
  """
  @spec schema(String.t()) :: map()
  for name <- @names do
    schema = Inline.schema(@dir, name)
    def schema(unquote(name)), do: unquote(Macro.escape(schema))
  end

  @doc "Returns the OpenAPI document, with `$ref`s to other files inlined."
  @spec openapi() :: map()
  def openapi, do: @document

  @doc "Lists every operation, ordered by path."
  @spec operations() :: [operation()]
  def operations, do: @operations

  @doc "Returns the operation with ID `id`, such as `agent.ask`, or `nil`."
  @spec operation(String.t()) :: operation() | nil
  for %{id: id} = operation <- @operations do
    def operation(unquote(id)), do: unquote(Macro.escape(operation))
  end

  def operation(_id), do: nil

  @doc false
  @spec __mix_recompile__?() :: boolean()
  def __mix_recompile__? do
    files =
      @dir
      |> Path.join("*.json")
      |> Path.wildcard()
      |> Enum.sort()

    files != @files
  end
end
