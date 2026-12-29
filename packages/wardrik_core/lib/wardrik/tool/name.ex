defmodule Wardrik.Tool.Name do
  @moduledoc """
  Turns a tool's name into a name that model providers accept.

  `Wardrik.Tool` describes a tool and its name.

  Model providers accept a tool name only when it has at most 64 characters, and only letters,
  digits, `_` and `-`. A tool's name can break these rules. For example, an MCP server adds its
  prefix to each tool name, and MCP allows `.` in names.

  Wardrik sends the model `for_model/1` of each tool's name. When the model calls a tool, Wardrik
  changes the name in the call back to the tool's own name. Policies, approvals, events and the
  conversation history show only the tool's own name. You don't need to set anything up.

      Wardrik.Tool.Name.for_model("linear__search_issues")
      #=> "linear__search_issues"

      Wardrik.Tool.Name.for_model("billing__INVOICES_CREATE_INVOICE_LINE_ITEM_WITH_TAX_AND_DISCOUNT_DETAILS")
      #=> "billing__INVOICES_CREATE_INVOICE_LINE_ITEM_WITH_TAX_AND_3a18ccff"

      Wardrik.Tool.Name.for_model("docs.search")
      #=> "docs_search_a7e557a3"

  `for_model/1` returns a name that follows the rules unchanged. For any other name, it keeps the
  first 55 characters and replaces each character other than a letter, digit or `_` with `_`. It
  then adds `_` and the first 8 hex digits of the full name's SHA-256 hash. The same name always
  gives the same result, so the model sees the same name in every turn and on every node.

  Models understand short, readable names better than shortened ones. When you choose tool names,
  keep them within 64 characters.
  """

  @kept 55

  @doc "Returns the name the model sees for the tool named `name`."
  @spec for_model(String.t()) :: String.t()
  def for_model(name) when is_binary(name) do
    if ReqLLM.Tool.valid_name?(name), do: name, else: shorten(name)
  end

  defp shorten(name) do
    kept =
      name
      |> String.replace(~r/[^A-Za-z0-9_]/u, "_")
      |> String.replace(~r/^(?=[0-9])/, "_")
      |> String.slice(0, @kept)

    kept <> "_" <> hash(name)
  end

  defp hash(name) do
    :sha256
    |> :crypto.hash(name)
    |> Base.encode16(case: :lower)
    |> binary_part(0, 8)
  end
end
