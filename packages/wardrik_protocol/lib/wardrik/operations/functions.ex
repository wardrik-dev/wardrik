defmodule Wardrik.Operations.Functions do
  @moduledoc false

  alias Wardrik.Operations.Types

  defmacro __using__(prefix: prefix) do
    for operation <- WardrikProtocol.operations(),
        prefix(operation) == prefix,
        function <- functions(operation) do
      function
    end
  end

  @doc "Returns the module whose functions do the operations named `prefix.*`."
  @spec module(String.t()) :: module()
  def module(prefix),
    do: Module.concat(Wardrik, Macro.camelize(prefix))

  @doc "Returns the prefix of `operation`'s ID, which names its module."
  @spec prefix(WardrikProtocol.operation()) :: String.t()
  def prefix(%{id: id}), do: hd(parts(id))

  @doc "Returns the name of the function that does `operation`."
  @spec name(WardrikProtocol.operation()) :: atom()
  def name(%{id: id}) do
    id
    |> parts()
    |> List.last()
    |> String.to_atom()
  end

  @doc "Returns the names of `operation`'s path parameters, in the order its route takes them."
  @spec path(WardrikProtocol.operation()) :: [String.t()]
  def path(%{path: path}) do
    ~r/\{(\w+)\}/
    |> Regex.scan(path, capture: :all_but_first)
    |> List.flatten()
  end

  @named ~w(agent.decide)

  @doc """
  Returns whether `operation`'s function takes one keyword list naming its path parameters: one
  with two or more, so their IDs can't be swapped, and `agent.decide`. `agent.decide` names its
  agent beside its decisions, but its path doesn't show the agent, so the list names it.
  """
  @spec named?(WardrikProtocol.operation()) :: boolean()
  def named?(%{id: id} = operation),
    do: id in @named or match?([_first, _second | _more], path(operation))

  defp parts(id), do: String.split(id, ".", parts: 2)

  defp functions(%{stream: true} = operation),
    do: [run(operation), stream(operation)]

  defp functions(operation), do: [run(operation)]

  defp run(operation),
    do: define(operation, name(operation), operation.summary, quote(do: term()), &handle_run/3)

  defp stream(operation) do
    define(
      operation,
      :"stream_#{name(operation)}",
      stream_lead(operation),
      quote(do: {:ok, Enumerable.t()}),
      &handle_stream/3
    )
  end

  defp stream_lead(%{id: "agent.timeline"} = operation),
    do:
      "#{operation.summary}, then follow each change as it happens. Returns `{:ok, stream}` of maps: the newest page first, with `\"items\"` and `\"more\"`, then for each change the items it touched, `\"cleared\"` or a streamed `\"delta\"`."

  defp stream_lead(%{id: "workflow_runs.get"} = operation),
    do:
      "#{operation.summary}, then follow each change as it happens. Returns `{:ok, stream}` of `%Wardrik.WorkflowRun{}`: the run as it is, then the run again each time it changes. The stream stays open after the run ends, because running its failed jobs again changes the same run."

  defp stream_lead(operation),
    do:
      "#{operation.summary}, then follow new events as they arrive. Returns `{:ok, stream}` of `{%Wardrik.Event{}, cursor}` pairs."

  defp handle_run(id, scope, input) do
    quote do
      with {:ok, output} <- Wardrik.Scope.run(unquote(scope), unquote(id), unquote(input)),
           do: Types.decode(unquote(id), output)
    end
  end

  defp handle_stream(id, scope, input) do
    quote do
      with {:ok, stream} <- Wardrik.Scope.stream(unquote(scope), unquote(id), unquote(input)),
           do: {:ok, Types.decode_stream(unquote(id), stream)}
    end
  end

  defp define(operation, name, lead, ok, body) do
    parameters = path(operation)
    scope = Macro.var(:scope, __MODULE__)
    given = Macro.var(:input, __MODULE__)

    {arguments, types, input} =
      if named?(operation),
        do: build_named_function(operation, parameters, given),
        else: arguments(operation, parameters, given)

    quote do
      @doc unquote(doc(operation, name, lead, parameters))
      @spec unquote(name)(Wardrik.Scope.t(), unquote_splicing(types)) ::
              unquote(ok) | :ok | {:error, Wardrik.Error.t()}
      def unquote(name)(unquote(scope), unquote_splicing(arguments)) do
        unquote(body.(operation.id, scope, input))
      end
    end
  end

  # Named path parameters are in the input, beside the conversation where there is one.
  defp build_named_function(%{id: id}, parameters, given) do
    keys = Enum.map(parameters, &String.to_atom/1)
    input = quote(do: Types.encode_named_input(unquote(id), unquote(given), unquote(keys)))
    {[given], [quote(do: keyword())], input}
  end

  defp arguments(%{id: id} = operation, parameters, given) do
    arguments = Enum.map(parameters, &Macro.var(String.to_atom(&1), __MODULE__))
    types = Enum.map(parameters, fn _parameter -> quote(do: String.t() | struct()) end)
    named = Enum.map(arguments, fn argument -> quote(do: Types.path(unquote(argument))) end)
    path_input = {:%{}, [], Enum.zip(parameters, named)}

    input =
      quote do
        unquote(id)
        |> Types.encode(unquote(given))
        |> then(&Types.validate_fields!(unquote(id), &1))
        |> Map.merge(unquote(path_input))
      end

    {arguments ++ [quote(do: unquote(given) \\ [])], types ++ [quote(do: term())], input}
    |> fieldless(operation, path_input)
    |> conversation(operation)
  end

  # An operation with no input of its own takes none: only its path parameters, and opts.
  defp fieldless({arguments, types, input}, operation, path_input) do
    if Types.fields(operation) == [],
      do: {Enum.drop(arguments, -1), Enum.drop(types, -1), path_input},
      else: {arguments, types, input}
  end

  # An operation on a conversation takes it in `opts`, whatever form its input takes.
  defp conversation(arguments, %{conversation: nil}), do: arguments

  defp conversation({arguments, types, input}, _operation) do
    opts = Macro.var(:opts, __MODULE__)

    {arguments ++ [quote(do: unquote(opts) \\ [])], types ++ [quote(do: keyword())],
     quote(do: Types.conversation(unquote(input), unquote(opts)))}
  end

  defp doc(operation, name, lead, parameters) do
    route = "`#{String.upcase(operation.method)} #{operation.path}`"

    [
      sentence(lead),
      example(operation, name, parameters),
      operation.description,
      hold(operation),
      route
    ]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join("\n\n")
  end

  defp sentence(text), do: if(String.ends_with?(text, "."), do: text, else: text <> ".")

  @samples %{
    "agent" => ~s("agt_1"),
    "interrupt" => ~s("call_1"),
    "call" => ~s("call_1"),
    "trigger" => ~s("daily"),
    "secret" => ~s("s3cret"),
    "channel" => ~s("slack"),
    "path" => ~s("events")
  }

  # One call in the form a caller writes, from the operation's path parameters and fields.
  defp example(operation, name, parameters) do
    call = "#{inspect(module(prefix(operation)))}.#{name}"
    "    #{call}(#{Enum.join(["scope" | example_arguments(operation, parameters)], ", ")})"
  end

  defp example_arguments(operation, parameters) do
    if named?(operation),
      do: build_named_example(operation, parameters),
      else: positional_example(operation, parameters)
  end

  defp build_named_example(operation, parameters) do
    required = Map.get(operation.input, "required", []) -- parameters

    Enum.map(parameters, &"#{&1}: #{Map.get(@samples, &1, ~s("..."))}") ++
      Enum.map(required, &"#{&1}: #{&1}")
  end

  defp positional_example(operation, parameters) do
    path = Enum.map(parameters, &Map.get(@samples, &1, ~s("...")))
    if Types.fields(operation) == [], do: path, else: path ++ ["input"]
  end

  defp hold(%{conversation: nil}), do: nil

  defp hold(_operation),
    do: ~s(Add `conversation: "C1"` to act on one of the agent's conversations.)
end
