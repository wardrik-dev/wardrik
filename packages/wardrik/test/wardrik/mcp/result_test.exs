defmodule Wardrik.MCP.ResultTest do
  use ExUnit.Case, async: true

  alias Anubis.MCP.Error
  alias Anubis.MCP.Response
  alias Wardrik.MCP.Result

  test "joins the text of each part, and says what it can't show" do
    content = [
      %{"type" => "text", "text" => "one"},
      %{"type" => "resource", "resource" => %{"text" => "two"}},
      %{"type" => "image", "data" => "…"}
    ]

    assert {:ok, "one\ntwo\n[A part of type image isn't shown here.]"} =
             Result.answer({:ok, %Response{result: %{"content" => content}}})
  end

  test "answers a protocol error with its message" do
    assert {:error, "Method not found"} =
             Result.answer({:error, %Error{code: -32_601, message: "Method not found"}})

    assert {:error, "closed"} = Result.answer({:error, :closed})

    closed =
      Error.transport(:send_failure, %{original_reason: %Mint.TransportError{reason: :closed}})

    assert Result.describe(closed) == "Send Failure: socket closed"
  end

  test "answers a refused request with what the server said, and doesn't call it passing" do
    body =
      ~s({"jsonrpc":"2.0","id":"1","error":{"code":-32020,"message":"missing Mcp-Param-owner header"}})

    error = Error.transport(:send_failure, %{original_reason: {:http_error, 400, body}})

    assert {:error, "Send Failure: HTTP 400: missing Mcp-Param-owner header"} =
             Result.answer({:error, error})

    refute Result.passing?(error)

    decoded = Error.transport(:send_failure, %{original_reason: {:http_error, 502, %{"x" => 1}}})
    assert {:error, ~s(Send Failure: HTTP 502: {"x":1})} = Result.answer({:error, decoded})

    unavailable = Error.transport(:send_failure, %{original_reason: {:http_error, 503, ""}})
    assert Result.passing?(unavailable)
  end
end
