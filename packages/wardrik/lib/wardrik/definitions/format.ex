defmodule Wardrik.Definitions.Format do
  @moduledoc false

  @behaviour Wardrik.Format

  alias Wardrik.Triggers.Conditions

  @impl Wardrik.Format
  def version, do: 2

  @impl Wardrik.Format
  def dump(definition), do: definition

  @impl Wardrik.Format
  def load(1, %{"triggers" => triggers} = definition) when is_list(triggers),
    do: {:ok, %{definition | "triggers" => Enum.map(triggers, &Conditions.rewrite_trigger/1)}}

  def load(1, definition), do: {:ok, definition}
  def load(2, definition), do: {:ok, definition}
end
