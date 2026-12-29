defmodule WardrikGateway.Line do
  @moduledoc false

  @enforce_keys [:requests, :deadlines]
  defstruct [:requests, :deadlines]

  @type arrival() :: non_neg_integer()
  @type request() :: %{
          :ref => reference(),
          :caller => GenServer.from(),
          :models => [String.t()],
          :deadline => integer(),
          optional(:since) => integer()
        }
  @type t() :: %__MODULE__{
          requests: :gb_trees.tree(arrival(), request()),
          deadlines: :gb_sets.set({integer(), arrival()})
        }

  @spec new() :: t()
  def new, do: %__MODULE__{requests: :gb_trees.empty(), deadlines: :gb_sets.empty()}

  @doc "Adds `request`, which arrived after every request in the line."
  @spec add(t(), arrival(), request()) :: t()
  def add(line, arrival, request) do
    %{
      line
      | requests: :gb_trees.insert(arrival, request, line.requests),
        deadlines: :gb_sets.add({request.deadline, arrival}, line.deadlines)
    }
  end

  @spec remove(t(), arrival()) :: t()
  def remove(line, arrival) do
    {request, requests} = :gb_trees.take(arrival, line.requests)
    deadlines = :gb_sets.delete({request.deadline, arrival}, line.deadlines)
    %{line | requests: requests, deadlines: deadlines}
  end

  @spec empty?(t()) :: boolean()
  def empty?(line), do: :gb_trees.is_empty(line.requests)

  @doc "Returns the oldest request, with its arrival."
  @spec oldest(t()) :: {arrival(), request()}
  def oldest(line), do: :gb_trees.smallest(line.requests)

  @doc "Returns the oldest request that can wait until `time`, with its arrival, or `nil`."
  @spec find_oldest(t(), integer()) :: {arrival(), request()} | nil
  def find_oldest(line, time) do
    {latest, _arrival} = :gb_sets.largest(line.deadlines)

    if latest >= time do
      line.requests
      |> :gb_trees.iterator()
      |> :gb_trees.next()
      |> find_waiting_until(time)
    end
  end

  defp find_waiting_until({arrival, %{deadline: deadline} = request, _rest}, time)
       when deadline >= time,
       do: {arrival, request}

  defp find_waiting_until({_arrival, _request, rest}, time) do
    rest
    |> :gb_trees.next()
    |> find_waiting_until(time)
  end

  @doc "Returns the requests whose deadlines are before `time`, the earliest deadline first."
  @spec list_due(t(), integer()) :: [request()]
  def list_due(line, time) do
    line.deadlines
    |> :gb_sets.iterator()
    |> :gb_sets.next()
    |> list_before(time)
    |> Enum.map(&:gb_trees.get(&1, line.requests))
  end

  defp list_before({{deadline, arrival}, rest}, time) when deadline < time do
    later =
      rest
      |> :gb_sets.next()
      |> list_before(time)

    [arrival | later]
  end

  defp list_before(_none_or_later, _time), do: []

  @spec earliest_deadline(t()) :: integer()
  def earliest_deadline(line) do
    {deadline, _arrival} = :gb_sets.smallest(line.deadlines)
    deadline
  end
end
