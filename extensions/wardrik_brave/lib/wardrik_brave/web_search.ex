defmodule WardrikBrave.WebSearch do
  @moduledoc """
  The `web_search` tool, for code that builds it without a capability. Use `WardrikBrave.tools/2` instead.
  This module is deprecated, and `wardrik_brave` 0.2.0 removes it.
  """

  alias Wardrik.Search.Request

  @doc "Returns the tool. `brave` is a started name or inline settings. See `WardrikBrave.settings/1`."
  @deprecated "Use WardrikBrave.tools/2. wardrik_brave 0.2.0 removes this function."
  @spec tool(atom() | map(), Wardrik.Context.t() | nil) :: Wardrik.Tool.t()
  def tool(brave, context \\ nil) do
    [tool] = WardrikBrave.tools(context, brave: brave)
    tool
  end

  @doc "Runs one search with the tool's arguments."
  @deprecated "Use WardrikBrave.search/2. wardrik_brave 0.2.0 removes this function."
  @spec run(atom() | map(), map(), Wardrik.Context.t()) :: {:ok, map()} | {:error, String.t()}
  def run(brave, args, context) do
    with {:ok, request} <- Request.read(args, context),
         {:ok, results} <- WardrikBrave.search(request, brave: brave),
         do: {:ok, %{"results" => results, "count" => length(results)}}
  end

  @doc "Returns the API parameters for the tool's arguments and date window."
  @deprecated "Use WardrikBrave.search/2, which builds them. wardrik_brave 0.2.0 removes this function."
  @spec body(map(), String.t() | nil) :: map()
  def body(args, window) do
    params = %{
      "q" => args[:query],
      "count" => args[:count] || 10,
      "maximum_number_of_tokens" => args[:max_tokens] || 4_096,
      "freshness" => window
    }

    Map.reject(params, fn {_key, value} -> is_nil(value) end)
  end
end
