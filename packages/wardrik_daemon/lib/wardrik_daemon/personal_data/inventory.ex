defmodule WardrikDaemon.PersonalData.Inventory do
  @moduledoc """
  What `WardrikDaemon.PersonalData` finds that the deployment holds about one person.

    * `:agents` - the IDs of the person's own agents.
    * `:conversations` - `{agent, conversation}` tuples for the person's private conversations on
      agents that aren't theirs.
    * `:secrets` - `{name, kind}` tuples for the person's secrets and connections in the vault.
      Their values are never read.
    * `:owned` - `{kind, name}` tuples for what the person saved, such as MCP servers and policies.
    * `:suggestions` - the names of the suggestions agents made for the person.
    * `:knowledge` - the paths of the person's shared knowledge files.
    * `:runs` - the IDs of the workflow runs that the person started or owns.
    * `:installations` - `{channel, workspace}` tuples for the chat installations that the person
      added.
    * `:tokens` - the IDs of the API tokens that act as the person.
    * `:shared` - the shared conversations that the person started on agents that aren't theirs,
      given as `{agent, conversation}`. Other people read them too, so erasure reports them and
      leaves them.
  """

  @enforce_keys [
    :agents,
    :conversations,
    :secrets,
    :owned,
    :suggestions,
    :knowledge,
    :runs,
    :installations,
    :tokens,
    :shared
  ]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{
          agents: [String.t()],
          conversations: [{String.t(), String.t()}],
          secrets: [{String.t(), atom()}],
          owned: [{String.t(), String.t()}],
          suggestions: [String.t()],
          knowledge: [String.t()],
          runs: [String.t()],
          installations: [{String.t(), String.t()}],
          tokens: [String.t()],
          shared: [{String.t(), String.t()}]
        }

  @doc "Returns how many of each the inventory holds, by field name."
  @spec count(t()) :: %{String.t() => non_neg_integer()}
  def count(%__MODULE__{} = inventory) do
    inventory
    |> Map.from_struct()
    |> Map.new(fn {field, items} -> {Atom.to_string(field), length(items)} end)
  end
end
