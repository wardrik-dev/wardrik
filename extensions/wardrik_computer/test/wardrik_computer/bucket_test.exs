defmodule WardrikComputer.BucketTest do
  use ExUnit.Case, async: true

  alias WardrikComputer.Bucket
  alias WardrikComputer.Media
  alias WardrikComputer.Test.Vault

  @opts [
    bucket: "media",
    endpoint: "https://account.r2.example",
    access_key_id: "AKIAIOSFODNN7EXAMPLE",
    secret_access_key: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
    public_url: "https://media.acme.test/"
  ]
  @acme %Wardrik.Principal{id: "acme"}
  @random String.duplicate("a", 32)

  defp stub(respond), do: @opts ++ [req_options: [plug: respond, retry: false]]

  defp send_list(conn, objects, next \\ "") do
    contents =
      for {key, modified} <- objects,
          do: "<Contents><Key>#{key}</Key><LastModified>#{modified}</LastModified></Contents>"

    Plug.Conn.send_resp(
      conn,
      200,
      ~s(<?xml version="1.0" encoding="UTF-8"?><ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">#{contents}#{next}</ListBucketResult>)
    )
  end

  test "signs a URL as AWS's documentation does" do
    url =
      Bucket.sign_url(
        :get,
        "https://examplebucket.s3.amazonaws.com/test.txt",
        [],
        ~U[2013-05-24 00:00:00Z],
        @opts ++ [region: "us-east-1", expires: 86_400]
      )

    assert url =~
             "X-Amz-Signature=aeeed9bbccd4d02ee5c0109b86d86835f995330da4c265957d157751f604d404"
  end

  test "an upload is for one file of one type and size, and its link can't be guessed" do
    media = %Media{name: "log in (1).png", type: "image/png", bytes: 9}
    assert {:ok, one} = Bucket.create_upload(media, @opts)
    assert {:ok, two} = Bucket.create_upload(media, @opts)

    assert one.link =~
             ~r"\Ahttps://media.acme.test/wardrik-media/[a-z2-7]{32}/log-in-1-.png\z"

    assert one.link != two.link
    assert DateTime.diff(one.expires_at, DateTime.utc_now(), :day) in 29..30
    assert one.headers == [{"content-type", "image/png"}]
    assert one.url =~ "https://account.r2.example/media/wardrik-media/"
    assert one.url =~ "X-Amz-SignedHeaders=content-length%3Bcontent-type%3Bhost"
    refute one.url =~ @opts[:secret_access_key]
  end

  test "deletes only its own files older than keep_days, from every page" do
    test = self()
    old = "2020-01-01T00:00:00.000Z"
    new = DateTime.to_iso8601(DateTime.utc_now())

    opts =
      stub(fn
        %{method: "DELETE"} = conn ->
          send(test, {:deleted, conn.request_path})
          Plug.Conn.send_resp(conn, 204, "")

        conn ->
          case Plug.Conn.fetch_query_params(conn).query_params do
            %{"continuation-token" => "more"} ->
              send_list(conn, [{"wardrik-media/#{@random}/b.png", old}])

            %{"prefix" => "wardrik-media/"} ->
              send_list(
                conn,
                [
                  {"wardrik-media/#{@random}/a.png", old},
                  {"wardrik-media/#{@random}/new.png", new},
                  {"wardrik-media/logo.png", old},
                  {"wardrik-media/écran.png", old}
                ],
                "<NextContinuationToken>more</NextContinuationToken>"
              )
          end
      end)

    assert Bucket.check(opts) == {:ok, "answers, with 3 shared files"}
    assert Bucket.delete_expired(opts) == {:ok, 2}
    assert_received {:deleted, "/media/wardrik-media/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/a.png"}
    assert_received {:deleted, "/media/wardrik-media/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/b.png"}
    refute_received {:deleted, _path}
  end

  test "says which bucket refuses, or doesn't answer" do
    refusing = stub(&Plug.Conn.send_resp(&1, 403, "<Error/>"))
    assert Bucket.delete_expired(refusing) == {:error, "The bucket media answered 403."}

    silent = stub(&Req.Test.transport_error(&1, :econnrefused))
    assert {:error, "The bucket media didn't answer: " <> _why} = Bucket.check(silent)
  end

  test "looks the access key up on each request, and says which part is missing" do
    media = %Media{name: "a.png", type: "image/png", bytes: 9}
    opts = Keyword.drop(@opts, [:access_key_id, :secret_access_key])

    saved = %{
      "MEDIA_ACCESS_KEY_ID" => {:ok, "FRESH"},
      "MEDIA_SECRET_ACCESS_KEY" => {:ok, "s3cret"}
    }

    assert {:ok, upload} =
             Bucket.create_upload(media, opts ++ [keys: {Vault, saved}, principal: @acme])

    assert upload.url =~ "X-Amz-Credential=FRESH%2F"

    missing = %{saved | "MEDIA_SECRET_ACCESS_KEY" => {:error, :not_found}}
    opts = opts ++ [keys: {Vault, missing}, principal: @acme]
    why = "there's no MEDIA_SECRET_ACCESS_KEY"

    for result <- [
          Bucket.create_upload(media, opts),
          Bucket.delete_expired(opts),
          Bucket.check(opts)
        ] do
      assert {:error, message} = result
      assert message =~ why
    end
  end
end
