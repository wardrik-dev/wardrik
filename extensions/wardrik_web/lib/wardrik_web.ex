defmodule WardrikWeb do
  @moduledoc """
  Adds a dashboard for your agents to your Phoenix app. On it you can read what each agent did,
  talk to an agent, approve the calls that wait, and see the audit log and the cluster's nodes.

  You mount it in your router with one line, in the same way that you mount Phoenix LiveDashboard:

      import WardrikWeb.Router

      scope "/" do
        pipe_through :browser
        wardrik_dashboard "/wardrik", resolver: {MyAppWeb.WardrikResolver, []}
      end

  The resolver is a module of yours that turns the signed-in user into a `Wardrik.Scope`: see
  `WardrikWeb.Resolver`. Everything that a person does on the dashboard runs in that scope, so
  your authorizer checks it. [Who may do what](https://hexdocs.pm/wardrik/access.html) introduces
  scopes and authorizers.

  `WardrikWeb.Router` lists what your endpoint needs. When the dashboard runs, turn on more pages
  with modules such as `WardrikWeb.Policies` and `WardrikWeb.Workflows`, or add your own with
  `WardrikWeb.Extension`.
  """

  @doc "Returns the path to a dashboard page, with each of `segments` URL-encoded."
  @spec path(WardrikWeb.Dashboard.t(), [String.t()], map()) :: String.t()
  def path(%WardrikWeb.Dashboard{prefix: prefix}, segments, query \\ %{}) do
    path =
      Enum.map_join(segments, fn segment ->
        "/" <> URI.encode(segment, &URI.char_unreserved?/1)
      end)

    path = String.trim_trailing(prefix, "/") <> path
    path = if path == "", do: "/", else: path

    case Map.reject(query, fn {_key, value} -> value in [nil, ""] end) do
      empty when map_size(empty) == 0 -> path
      query -> path <> "?" <> URI.encode_query(query)
    end
  end
end
