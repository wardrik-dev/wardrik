defmodule WardrikDaemon.HTTPTest do
  use ExUnit.Case, async: true

  import WardrikDaemon.Test

  alias WardrikDaemon.Client

  setup context do
    context = dirs(context)
    port = free_port()

    write(context, "config.yaml", """
    org: payments
    http: {port: #{port}}
    web: {enabled: false}
    defaults: {model: #{model()}}
    """)

    context = start_daemon(context)
    Map.put(context, :url, "http://127.0.0.1:#{port}")
  end

  defp spec_routes do
    for {path, methods} <- WardrikDaemon.HTTP.openapi()["paths"],
        {method, _operation} <- methods,
        do: {method, path}
  end

  test "serves each route its OpenAPI spec describes, and no other" do
    assert Enum.sort(WardrikDaemon.HTTP.routes()) == Enum.sort(spec_routes())

    for {_method, path} <- spec_routes() do
      assert String.starts_with?(path, [
               "/v1/owners/{owner}/",
               "/v1/tokens",
               "/v1/connections",
               "/v1/config",
               "/v1/health",
               "/v1/docs",
               "/v1/password"
             ])
    end
  end

  test "answers 401 on every route without a token that works", context do
    for {method, path} <- spec_routes(), secret <- [nil, "wdk_nope_nope"] do
      url =
        context.url <>
          String.replace(path, ["{owner}", "{name}", "{id}", "{provider}"], "payments")

      auth = if secret, do: [auth: {:bearer, secret}], else: []

      response =
        Req.request!(
          [method: String.to_existing_atom(method), url: url, retry: false, json: %{}] ++ auth
        )

      assert response.status == 401, "#{method} #{path}"
      assert %{"error" => %{"type" => "unauthorized"}} = response.body
      assert Req.Response.get_header(response, "www-authenticate") == ["Bearer"]
      assert [_request_id] = Req.Response.get_header(response, "request-id")
    end
  end

  test "serves Wardrik's operations beside its own", context do
    admin = %Client{url: context.url, secret: admin_secret(context)}
    assert {:ok, %{"agents" => _agents}} = Client.run(admin, "agents.list", %{})

    assert {:ok, %{"secrets" => _secrets}} =
             Client.run(admin, "secrets.list", %{"owner" => "payments"})

    assert {:error, "not_found", _message} =
             Client.run(admin, "secrets.list", %{"owner" => "payments/x/y"})

    response = Req.get!(context.url <> "/v1/owners/payments/nothing", retry: false)
    assert response.status == 404
    assert response.body["error"]["message"] == "There's no route here."
  end

  test "answers the next request on a connection after a large body", context do
    {:ok, conn} =
      Mint.HTTP.connect(:http, "127.0.0.1", URI.parse(context.url).port, mode: :passive)

    headers = [
      {"authorization", "Bearer #{admin_secret(context)}"},
      {"content-type", "application/json"}
    ]

    large = JSON.encode!(%{"files" => %{"README.md" => String.duplicate("a", 64_000)}})

    {conn, first} = request(conn, "POST", "/v1/owners/payments/packs/preview", headers, large)
    {_conn, second} = request(conn, "GET", "/v1/owners/payments/agents", headers, nil)

    assert first.status == 400
    assert second.status == 200
  end

  defp request(conn, method, path, headers, body) do
    {:ok, conn, ref} = Mint.HTTP.request(conn, method, path, headers, body)
    receive_response(conn, ref, %{status: nil})
  end

  defp receive_response(conn, ref, response) do
    {:ok, conn, parts} = Mint.HTTP.recv(conn, 0, 5_000)

    case Enum.reduce(parts, response, &add_part(&1, &2, ref)) do
      %{done: true} = response -> {conn, response}
      response -> receive_response(conn, ref, response)
    end
  end

  defp add_part({:status, ref, status}, response, ref), do: %{response | status: status}
  defp add_part({:done, ref}, response, ref), do: Map.put(response, :done, true)
  defp add_part(_part, response, _ref), do: response

  test "serves Wardrik's operations and its own as MCP tools", context do
    mcp = fn method, params ->
      Req.post!(context.url <> "/mcp",
        json: %{"jsonrpc" => "2.0", "id" => 1, "method" => method, "params" => params},
        auth: {:bearer, admin_secret(context)},
        retry: false
      ).body
    end

    names = for tool <- mcp.("tools/list", %{})["result"]["tools"], do: tool["name"]

    assert Enum.all?(
             ~w(agents_create agents_find tokens_create agent_ask agent_approve),
             &(&1 in names)
           )

    create =
      mcp.("tools/call", %{
        "name" => "agents_create",
        "arguments" => %{"owner" => "payments", "name" => "notes", "model" => model()}
      })

    assert %{"isError" => false, "structuredContent" => %{"id" => id, "name" => "notes"}} =
             create["result"]

    found =
      mcp.("tools/call", %{"name" => "agents_find", "arguments" => %{"owner" => "payments"}})

    assert %{"agents" => [%{"id" => ^id}]} = found["result"]["structuredContent"]

    read = mcp.("tools/call", %{"name" => "agent_definition", "arguments" => %{"agent" => id}})
    assert read["result"]["structuredContent"]["definition"]["model"] == model()

    refused = mcp.("tools/call", %{"name" => "tokens_revoke", "arguments" => %{}})
    assert %{"isError" => true} = refused["result"]

    response = Req.post!(context.url <> "/mcp", json: %{}, retry: false)
    assert response.status == 401
  end

  test "searches and reads the documentation for every caller with a token", context do
    person = %Client{url: context.url, secret: secret(context, "user:payments/@ana")}

    assert {:ok, %{"pages" => [%{"title" => "Triggers", "url" => url} | _rest]}} =
             Client.run(person, "docs.search", %{"query" => "triggers"})

    assert {:ok, %{"markdown" => "A trigger starts a run." <> _rest}} =
             Client.run(person, "docs.read", %{"url" => url})

    assert {:error, "not_found", _message} =
             Client.run(person, "docs.read", %{"url" => "https://nowhere/"})

    assert {:error, "invalid_request", _message} = Client.run(person, "docs.search", %{})
  end

  test "gives MCP clients the daemon's instructions and the documentation's tools", context do
    response =
      Req.post!(context.url <> "/mcp",
        json: %{
          "jsonrpc" => "2.0",
          "id" => 1,
          "method" => "initialize",
          "params" => %{"protocolVersion" => "2025-06-18"}
        },
        auth: {:bearer, secret(context, "user:payments/@ana")},
        retry: false
      )

    assert %{"instructions" => instructions, "serverInfo" => %{"title" => "Wardrik"}} =
             response.body["result"]

    assert instructions =~ "This deployment runs AI agents for the people of an organization."
    assert instructions =~ "docs_search"

    listed =
      Req.post!(context.url <> "/mcp",
        json: %{"jsonrpc" => "2.0", "id" => 2, "method" => "tools/list"},
        auth: {:bearer, secret(context, "user:payments/@ana")},
        retry: false
      )

    names = for tool <- listed.body["result"]["tools"], do: tool["name"]
    assert "docs_search" in names
    assert "docs_read" in names
  end

  defp admin_secret(context), do: secret(context, "user:admin")

  defp secret(context, subject) do
    {:ok, %{secret: secret}} =
      WardrikDaemon.Tokens.create(context.daemon_store,
        name: "test",
        subject: subject,
        expires: DateTime.add(DateTime.utc_now(), 1, :hour)
      )

    secret
  end
end
