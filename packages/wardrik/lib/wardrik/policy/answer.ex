defmodule Wardrik.Policy.Answer do
  @moduledoc false

  alias Wardrik.Context

  @doc """
  Records a person's answer to the interrupt `id` as `[:wardrik, :interrupt, :resolved]`.
  """
  @spec resolve(Context.t(), String.t(), term()) :: :ok
  def resolve(context, id, answer) do
    resolution = resolution(answer, context.resume.metadata)

    WardrikCore.Event.emit(
      context,
      [:wardrik, :interrupt, :resolved],
      %{},
      Map.merge(
        %{agent_id: context.agent_id, span: context.span, interrupt: %{id: id}},
        resolution
      )
    )

    :ok
  end

  defp resolution({:deny, reason}, %{expired: true}),
    do: %{decision: "expired", reason: reason}

  defp resolution(answer, metadata) do
    answer
    |> decision()
    |> put_present(:resolved_by, Map.get(metadata || %{}, :by))
  end

  defp decision(:approve), do: %{decision: "approved"}
  defp decision({:approve, note}), do: %{decision: "approved", note: note}
  defp decision({:deny, reason}), do: %{decision: "rejected", reason: reason}

  defp put_present(map, _key, nil), do: map
  defp put_present(map, key, value), do: Map.put(map, key, value)
end
