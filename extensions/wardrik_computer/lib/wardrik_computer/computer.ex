defmodule WardrikComputer.Computer do
  @moduledoc """
  One agent's computer for one piece of work, or the computer of one workflow machine.

  An agent's computer has an `id` that comes from the agent, the conversation, the template's name
  and the work's name, so the same work always finds the same computer. A workflow machine's
  computer has an `id` that comes from the machine and the template's name. An ID has at most 41 characters: lowercase letters,
  digits and single hyphens.
  """

  alias Wardrik.Context
  alias WardrikComputer.Template

  @enforce_keys [:id, :template]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{id: String.t(), template: Template.t()}

  @longest_name 24

  @doc "Returns the computer for `work` in the context's conversation."
  @spec new(Context.t(), Template.t(), String.t()) :: t()
  def new(%Context{} = context, %Template{} = template, work) do
    owner = {context.agent_id, context.conversation, template.name, work}
    %__MODULE__{id: shorten(work) <> "-" <> digest(owner), template: template}
  end

  @doc """
  Returns the computer for a workflow's `machine`, made from `template`. Every step of one machine
  finds the same computer.
  """
  @spec for_machine(String.t(), Template.t()) :: t()
  def for_machine(machine, %Template{} = template) do
    owner = {:machine, machine, template.name}
    %__MODULE__{id: shorten(machine) <> "-" <> digest(owner), template: template}
  end

  @doc "Returns 16 characters that identify `term`."
  @spec digest(term()) :: String.t()
  def digest(term) do
    binary = :erlang.term_to_binary(term, [:deterministic])

    :sha256
    |> :crypto.hash(binary)
    |> binary_part(0, 8)
    |> Base.encode16(case: :lower)
  end

  defp shorten(work) do
    work
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9]+/, "-")
    |> String.slice(0, @longest_name)
    |> String.trim("-")
    |> name_unnamed()
  end

  defp name_unnamed(""), do: "work"
  defp name_unnamed(name), do: name
end
