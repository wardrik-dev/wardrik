defmodule Wardrik.Credo.Check.SupervisedProcesses do
  use Credo.Check,
    base_priority: :high,
    category: :design,
    explanations: [
      check: """
      Every process is a child in a supervision tree, so it restarts when it crashes, stops when
      the tree stops, and shows up in the list of its supervisor's children.

          # nothing supervises it
          spawn(fn -> System.cmd("open", [url]) end)

          # the tree doesn't show the supervisor, and a crash in it takes this process down
          def init(opts) do
            {:ok, tasks} = Task.Supervisor.start_link()

          # both are children, and the supervisor's strategy says what restarts with what
          def init(opts) do
            children = [{Task.Supervisor, name: tasks}, {Server, tasks: tasks}]
            Supervisor.init(children, strategy: :one_for_all)

      A module's own `start_link`, and an application's `start`, are where a supervisor starts it.
      Where a process belongs outside the tree, such as a supervisor that lives as long as one
      call, say why in a comment and disable the check on that line.
      """
    ]

  @unsupervised [
    {Kernel, :spawn},
    {Kernel, :spawn_link},
    {Kernel, :spawn_monitor},
    {Process, :spawn},
    {Task, :start},
    {GenServer, :start}
  ]

  @starts [:start_link, {:start, 2}]

  @doc false
  @impl true
  def run(%SourceFile{} = source_file, params) do
    ctx = Context.build(source_file, params, __MODULE__)
    Credo.Code.prewalk(source_file, &walk/2, ctx).issues
  end

  defp walk({:@, _meta, _attribute}, ctx), do: {nil, ctx}

  defp walk({op, _meta, [head, body]}, ctx) when op in [:def, :defp] do
    name = function_name(head)
    {_body, ctx} = Macro.prewalk(body, ctx, &check(&1, &2, name))
    {nil, ctx}
  end

  defp walk(ast, ctx), do: {ast, ctx}

  defp function_name({:when, _meta, [head | _guards]}), do: function_name(head)
  defp function_name({:start, _meta, args}) when is_list(args), do: {:start, length(args)}
  defp function_name({name, _meta, _args}), do: name

  # Quoted code runs in another module.
  defp check({:quote, _meta, _code}, ctx, _function), do: {nil, ctx}

  defp check({{:., meta, [module, name]}, _call, args} = ast, ctx, function) when is_list(args),
    do: {ast, report(ctx, {module(module), name}, meta, function)}

  defp check({name, meta, args} = ast, ctx, function) when is_atom(name) and length(args) in [1, 3],
    do: {ast, report(ctx, {Kernel, name}, meta, function)}

  defp check(ast, ctx, _function), do: {ast, ctx}

  defp module({:__aliases__, _meta, parts}), do: Module.concat(parts)
  defp module(other), do: other

  defp report(ctx, {_module, name} = call, meta, function) do
    cond do
      call in @unsupervised -> put(ctx, meta, name, "Nothing supervises a process that #{name} starts.")
      name == :start_link and function not in @starts -> put(ctx, meta, name, "The supervision tree doesn't show what this starts.")
      true -> ctx
    end
  end

  defp put(ctx, meta, name, problem) do
    issue =
      format_issue(ctx,
        message: "#{problem} Make it a child of a supervisor, or say why not.",
        trigger: Atom.to_string(name),
        line_no: meta[:line]
      )

    put_issue(ctx, issue)
  end
end
