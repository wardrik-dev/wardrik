defmodule WardrikComputer.MediaServiceTest do
  use ExUnit.Case, async: true

  alias WardrikComputer.Media
  alias WardrikComputer.MediaService
  alias WardrikComputer.Test.Vault
  alias WardrikComputer.Upload

  @acme %Wardrik.Principal{id: "acme"}
  @media %Media{name: "login.png", type: "image/png", bytes: 9}

  defp stub(respond),
    do: [
      url: "https://media.test/uploads",
      token: "t0ken",
      req_options: [plug: respond, retry: false]
    ]

  defp answer(status, body) do
    stub(fn conn ->
      conn
      |> Plug.Conn.put_status(status)
      |> Req.Test.json(body)
    end)
  end

  test "asks the service for an upload, with the token and what the file is" do
    test = self()

    opts =
      stub(fn conn ->
        send(
          test,
          {conn.method, conn.request_path, Plug.Conn.get_req_header(conn, "authorization")}
        )

        body = Req.Test.raw_body(conn)
        send(test, {:body, JSON.decode!(body)})

        Req.Test.json(conn, %{
          url: "https://bucket.test/put",
          headers: %{"content-type" => "image/png"},
          link: "https://media.test/login.png",
          expires_at: "2027-01-14T09:30:00Z"
        })
      end)

    assert MediaService.create_upload(@media, opts) ==
             {:ok,
              %Upload{
                url: "https://bucket.test/put",
                headers: [{"content-type", "image/png"}],
                link: "https://media.test/login.png",
                expires_at: ~U[2027-01-14 09:30:00Z]
              }}

    assert_received {"POST", "/uploads", ["Bearer t0ken"]}
    assert_received {:body, %{"name" => "login.png", "type" => "image/png", "bytes" => 9}}
  end

  test "an upload needs no headers and no expiry" do
    opts = answer(201, %{url: "https://bucket.test/put", link: "https://media.test/a.png"})
    assert {:ok, %Upload{headers: [], expires_at: nil}} = MediaService.create_upload(@media, opts)
  end

  test "says why the service gives no upload" do
    for {opts, message} <- [
          {answer(422, %{error: "The file is too large."}),
           "The media service answered 422: The file is too large."},
          {answer(302, %{}), "The media service answered 302."},
          {answer(200, %{link: "https://media.test/a.png"}),
           "The media service's answer has no url and link for the file."},
          {answer(200, %{url: "https://b.test", link: "https://m.test", expires_at: "soon"}),
           "The media service's expires_at isn't an ISO 8601 time."},
          {stub(&Req.Test.transport_error(&1, :econnrefused)),
           "The media service didn't answer: connection refused"}
        ] do
      assert MediaService.create_upload(@media, opts) == {:error, message}
    end
  end

  test "checks the token, and leaves old files to the service" do
    accepting = answer(200, %{})
    refusing = answer(401, %{})

    assert MediaService.check(accepting) == {:ok, "answers"}
    assert MediaService.check(refusing) == {:error, "The media service answered 401."}
    assert MediaService.delete_expired(refusing) == {:ok, 0}
  end

  test "looks the token up on each request, and says when there's none" do
    test = self()

    opts =
      stub(fn conn ->
        send(test, {:token, Plug.Conn.get_req_header(conn, "authorization")})
        Req.Test.json(conn, %{})
      end)

    opts = Keyword.delete(opts, :token)
    saved = %{"MEDIA_TOKEN" => {:ok, "fresh"}}

    assert MediaService.check(opts ++ [keys: {Vault, saved}, principal: @acme]) ==
             {:ok, "answers"}

    assert_received {:token, ["Bearer fresh"]}

    missing = %{"MEDIA_TOKEN" => {:error, :not_found}}

    assert {:error, why} =
             MediaService.create_upload(
               @media,
               opts ++ [keys: {Vault, missing}, principal: @acme]
             )

    assert why =~ "Files can't be shared, because there's no MEDIA_TOKEN."
    refute_received {:token, _none}
  end
end
