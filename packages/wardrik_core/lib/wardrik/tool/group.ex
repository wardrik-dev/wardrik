defmodule Wardrik.Tool.Group do
  @moduledoc """
  A set of tools that serve one purpose, such as the tools of one MCP server.

  `Wardrik.ToolGroups` lets an agent open one when it needs it. [Tools](tools.md) introduces
  tools.

      crm = Wardrik.Tool.Group.new("crm", summary: "Look up customers and manage their orders.")

      Wardrik.Tool.new!(
        name: "crm_list_orders",
        description: "Lists a customer's open orders.",
        group: crm,
        run: &MyApp.CRM.list_orders/2
      )

  Put a tool in a group if the agent doesn't need it in every conversation. An agent with the
  `Wardrik.ToolGroups` capability can then open the group's tools when it needs them. Until then, the
  model sees only the group's name and summary, and the names of its tools if it has 300 or fewer.

  The model uses the summary to decide when to open the group. Keep it to one sentence, and put the
  details in each tool's own description.
  """

  @enforce_keys [:name]
  defstruct [:name, summary: ""]

  @type t :: %__MODULE__{name: String.t(), summary: String.t()}

  @doc """
  Returns the group `name`.

  ## Options

    * `:summary` - what the group's tools do, in one sentence. Empty by default.
  """
  @spec new(String.t(), keyword()) :: t()
  def new(name, opts \\ []), do: struct!(__MODULE__, Keyword.put(opts, :name, name))
end
