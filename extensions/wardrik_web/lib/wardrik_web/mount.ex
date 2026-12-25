defmodule WardrikWeb.Mount do
  @moduledoc false

  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView, only: [attach_hook: 4, redirect: 2]

  alias WardrikWeb.Dashboard
  alias WardrikWeb.Resolver.Request

  @doc """
  Assigns the scope the resolver returns, or redirects to the sign-in page. Assigns `:names` too,
  a function that names agents by ID as the resolver's `c:WardrikWeb.Resolver.names/3` does,
  `:models`, a function that lists models as its `c:WardrikWeb.Resolver.models/2` does, and
  `:timezone`, the deployment's time zone, from its `c:WardrikWeb.Resolver.timezone/2`.
  """
  @spec on_mount(
          Dashboard.t(),
          map() | :not_mounted_at_router,
          map(),
          Phoenix.LiveView.Socket.t()
        ) ::
          {:cont | :halt, Phoenix.LiveView.Socket.t()}
  def on_mount(%Dashboard{resolver: {resolver, opts}} = dashboard, params, session, socket) do
    dashboard = %{dashboard | prefix: fill_prefix(dashboard.prefix, params)}
    request = %Request{session: session, endpoint: socket.endpoint, assigns: socket.assigns}

    case resolver.scope(request, opts) do
      {:ok, scope} ->
        socket =
          socket
          |> assign(:scope, scope)
          |> assign(:names, names(resolver, request, opts))
          |> assign(:models, models(resolver, request, opts))
          |> assign(:timezone, read_timezone(resolver, request, opts))
          |> assign(:dashboard, dashboard)
          |> assign(:here, dashboard.prefix)
          |> attach_hook(:here, :handle_params, &here/3)
          |> WardrikWeb.Pause.attach(dashboard)

        {:cont, socket}

      {:error, _why} ->
        {:halt, redirect(socket, to: dashboard.sign_in)}
    end
  end

  defp fill_prefix(prefix, params) do
    prefix
    |> String.split("/")
    |> Enum.map_join("/", fn
      ":" <> name -> URI.encode(params[name], &URI.char_unreserved?/1)
      segment -> segment
    end)
  end

  defp names(resolver, request, opts) do
    if function_exported?(resolver, :names, 3),
      do: &resolver.names(request, &1, opts),
      else: fn _ids -> %{} end
  end

  defp models(resolver, request, opts) do
    if function_exported?(resolver, :models, 2),
      do: fn -> resolver.models(request, opts) end,
      else: fn -> [] end
  end

  defp read_timezone(resolver, request, opts) do
    if function_exported?(resolver, :timezone, 2),
      do: resolver.timezone(request, opts),
      else: "Etc/UTC"
  end

  defp here(_params, uri, socket), do: {:cont, assign(socket, :here, URI.parse(uri).path)}
end
