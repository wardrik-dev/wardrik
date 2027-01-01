defmodule WardrikWeb.Timeline.Chunk do
  @moduledoc """
  Groups a run's steps for a chat, so that the answer stands out from the work behind it.

  Neighbouring steps of work form one chunk, which the chat folds into one line: thinking, tool
  calls, tasks for delegates, and approvals that a person gave. These steps are chunks of their own:

    * a piece of the answer
    * a call or a task that failed or was denied
    * a call that shows something to the person, such as a surface, a sign-in or the form for a secret
    * a decision that rejected a call
  """

  alias WardrikWeb.Timeline

  @named 3

  @type step() :: {map(), non_neg_integer()}

  @doc """
  Groups `steps`, oldest first, into chunks. Each step comes with its index in the run.

      WardrikWeb.Timeline.Chunk.list([
        %{"type" => "thinking", "text" => "Hm."},
        %{"type" => "tool", "name" => "search", "status" => "ok"},
        %{"type" => "text", "text" => "Found it."}
      ])
      #=> [[{%{"type" => "thinking", ...}, 0}, {%{"type" => "tool", ...}, 1}], [{%{"type" => "text", ...}, 2}]]
  """
  @spec list([map()]) :: [[step()]]
  def list(steps) do
    steps
    |> Enum.with_index()
    |> Enum.chunk_by(&name_place/1)
  end

  defp name_place({step, index}), do: if(folds?(step), do: :work, else: index)

  defp folds?(%{"type" => "text"}), do: false
  defp folds?(%{"type" => "decision", "decision" => decision}), do: decision == "approved"
  defp folds?(%{"drawn" => [_ | _]}), do: false
  defp folds?(%{"result" => %{"authorization" => %{"url" => _url}}}), do: false
  defp folds?(%{"name" => "secret_request", "result" => %{"secret" => _secret}}), do: false
  defp folds?(%{"status" => status}), do: status not in ["error", "denied"]
  defp folds?(_thinking), do: true

  @doc """
  Says in one line what the steps of a chunk of work did, such as
  `"Used 2 tools: github/search, notes/save"`.
  """
  @spec describe([step()]) :: String.t()
  def describe([{%{"status" => "error"} = step, _index}]), do: "#{name_step(step)} failed"
  def describe([{%{"status" => "denied"} = step, _index}]), do: "#{name_step(step)} was denied"

  def describe(chunk) do
    steps = Enum.map(chunk, &elem(&1, 0))
    calls = Enum.filter(steps, &Map.has_key?(&1, "status"))
    {running, done} = Enum.split_with(calls, &(&1["status"] == "running"))
    say_work(name_all(done), name_all(running), List.last(steps))
  end

  defp name_all(calls), do: Enum.map(calls, &name_step/1)

  defp say_work([], [], %{"type" => "decision"} = step), do: describe_decision(step)
  defp say_work([], [], _thinking), do: "Thinking"
  defp say_work([], running, _last), do: "Using #{join_names(Enum.uniq(running))}"
  defp say_work([name], _running, _last), do: "Used #{name}"

  defp say_work(done, _running, _last) do
    case Enum.uniq(done) do
      [name] -> "Used #{name} #{length(done)} times"
      names -> "Used #{length(names)} tools: #{join_names(names)}"
    end
  end

  defp join_names(names) do
    {named, others} = Enum.split(names, @named)
    list = Enum.join(named, ", ")
    "#{list}#{count_others(others)}"
  end

  defp count_others([]), do: ""
  defp count_others(others), do: " and #{length(others)} more"

  @doc "The name a person reads for a tool call, or for a task that a delegate did."
  @spec name_step(map()) :: String.t()
  def name_step(%{"type" => "tool", "name" => name}), do: Timeline.tool_name(name)
  def name_step(%{"name" => name}), do: name || "a delegate"

  @doc "Says who decided about a call, and what they decided."
  @spec describe_decision(map()) :: String.t()
  def describe_decision(%{"decision" => "expired"} = step),
    do: "Nobody answered in time, so #{name_call(step)} was rejected."

  def describe_decision(%{"decision" => decision} = step),
    do: "#{name_person(step["by"])} #{decision} #{name_call(step)}."

  defp name_person(%{"name" => name}) when is_binary(name), do: name
  defp name_person(%{"id" => id}), do: id
  defp name_person(_nobody), do: "Someone"

  defp name_call(%{"name" => nil}), do: "the call"
  defp name_call(%{"name" => name}), do: Timeline.tool_name(name)

  @doc "Returns the answer in `steps` as the markdown that the model wrote, or `\"\"`."
  @spec join_answer([map()]) :: String.t()
  def join_answer(steps) do
    steps
    |> Enum.filter(&(&1["type"] == "text"))
    |> Enum.map_join("\n\n", & &1["text"])
  end
end
