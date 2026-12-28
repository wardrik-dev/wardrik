defmodule WardrikDaemon.Setup.Harness do
  @moduledoc """
  What every coding agent's setup step shares: its entry under `config.yaml`'s `harnesses`, and
  `policies/coding.yaml`. Under this policy, an agent sends the coding agent a task without asking,
  reading runs, each change asks a person, and deleting is refused.
  """

  alias WardrikDaemon.Setup
  alias WardrikDaemon.Setup.Machine

  @doc "Returns whether `config.yaml` has no harness `name`."
  @spec missing?(Machine.t(), String.t()) :: boolean()
  def missing?(%Machine{} = machine, name),
    do: not match?(%{"harnesses" => %{^name => _harness}}, Machine.config(machine))

  @doc "Returns the changes that add the harness `name`, its options the YAML `text`."
  @spec build_add_changes(String.t(), String.t()) :: [Setup.change()]
  def build_add_changes(name, text) do
    [
      {:entry, "config.yaml", "harnesses", name,
       "# Agents get a tool of the same name: tools: [#{name}]. It works in a scratch directory,\n" <>
         "# or on a branch of its own in a checkout, such as checkouts: {app: ~/src/app}.\n" <>
         text},
      {:write, "policies/coding.yaml", policy(name)}
    ]
  end

  defp policy(name) do
    """
    # For workers that code: a worker sends #{name} a task without asking. Reading runs, each change
    # asks a person, and deleting is refused.
    allow: [#{name}]
    deny: ["*/delete"]
    default: {read_only: allow, else: ask}
    """
  end
end
