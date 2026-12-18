defmodule WardrikDaemon.Test.Notes do
  @moduledoc """
  Serves an HTTP API's OpenAPI description at `/openapi.json` and its one operation, `GET /notes`, and
  tells the test of each request.
  """
  @behaviour Plug

  @description %{
    "openapi" => "3.0.0",
    "info" => %{"title" => "Notes", "version" => "1"},
    "components" => %{
      "securitySchemes" => %{"token" => %{"type" => "http", "scheme" => "bearer"}}
    },
    "security" => [%{"token" => []}],
    "paths" => %{
      "/notes" => %{
        "get" => %{
          "operationId" => "notes_list",
          "responses" => %{"200" => %{"description" => "The notes."}}
        }
      }
    }
  }

  @impl Plug
  def init(test), do: test

  @impl Plug
  def call(%Plug.Conn{request_path: "/openapi.json"} = conn, test) do
    send(test, :described)
    Req.Test.json(conn, @description)
  end

  def call(%Plug.Conn{request_path: "/notes"} = conn, test) do
    send(test, {:called, Plug.Conn.get_req_header(conn, "authorization")})
    Req.Test.json(conn, [%{"text" => "Hi."}])
  end

  def call(conn, _test), do: Plug.Conn.send_resp(conn, 404, "")
end
