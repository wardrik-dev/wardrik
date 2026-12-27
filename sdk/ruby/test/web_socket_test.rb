# frozen_string_literal: true

require "test_helper"
require "socket"

class WebSocketTest < Minitest::Test
  def setup
    WebMock.allow_net_connect!
    @server = TCPServer.new("127.0.0.1", 0)
    @url = "http://127.0.0.1:#{@server.addr[1]}/v1/workers"
  end

  def teardown
    @server.close
    WebMock.disable_net_connect!
  end

  def serve(&block)
    Thread.new do
      client = @server.accept
      request = +""
      request << client.gets until request.end_with?("\r\n\r\n")
      block.call(client, request)
    ensure
      client&.close
    end
  end

  def accept(client, request)
    key = request[/Sec-WebSocket-Key: (\S+)/, 1]
    accept = Digest::SHA1.base64digest(key + Wardrik::WebSocket::ACCEPT_SUFFIX)
    client.write("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: #{accept}\r\n\r\n")
  end

  def read_masked(client)
    head = client.read(2).bytes
    length = head[1] & 0x7F
    mask = client.read(4).bytes
    client.read(length).bytes.each_with_index.map { |byte, index| byte ^ mask[index % 4] }.pack("C*")
  end

  def test_sends_and_reads_text_messages
    seen = Queue.new
    server = serve do |client, request|
      seen << request
      accept(client, request)
      seen << read_masked(client)
      client.write([0x01, 3].pack("CC") + "hel" + [0x80, 2].pack("CC") + "lo")
      sleep 0.2
    end

    socket = Wardrik::WebSocket.open(@url, headers: {"Authorization" => "Bearer wdk_1"}, keepalive: 5)
    socket.send_text("ping?")

    assert_includes seen.pop, "Authorization: Bearer wdk_1"
    assert_equal "ping?", seen.pop
    assert_equal "hello", socket.read
    socket.close
    server.join
  end

  def test_raises_the_error_of_a_refused_upgrade
    serve do |client, _request|
      body = %({"error":{"type":"unauthorized","message":"The token was revoked."}})
      client.write("HTTP/1.1 401 Unauthorized\r\ncontent-length: #{body.bytesize}\r\n\r\n#{body}")
    end

    error = assert_raises(Wardrik::AuthenticationError) do
      Wardrik::WebSocket.open(@url, headers: {}, keepalive: 5)
    end
    assert_equal "The token was revoked.", error.message
  end
end
