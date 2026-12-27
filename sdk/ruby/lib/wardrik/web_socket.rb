# frozen_string_literal: true

require "digest/sha1"
require "openssl"
require "socket"
require "uri"

module Wardrik
  # A WebSocket client connection that sends and receives text messages. Uses only the standard
  # library. Any thread can send; one thread reads.
  #
  # @api private
  class WebSocket
    ACCEPT_SUFFIX = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
    TEXT = 0x1
    CLOSE = 0x8
    PING = 0x9
    PONG = 0xA
    CONTINUATION = 0x0
    # Seconds to wait for a connection. A server node that has gone often never answers, and a
    # short wait lets the worker try again sooner, which may reach a node that is up.
    CONNECT_TIMEOUT = 3

    # Raised when the connection closes, or goes quiet for longer than the keepalive allows.
    class Closed < StandardError; end

    # Opens a connection to `url`, an `http` or `https` URL, with extra request headers.
    #
    # @raise [Wardrik::APIStatusError] if the server answers the upgrade with an HTTP error
    # @raise [Wardrik::APIConnectionError] if the server can't be reached
    def self.open(url, headers:, keepalive:)
      uri = URI(url)
      new(connect(uri), uri, headers, keepalive)
    rescue *Http::CONNECTION_ERRORS => e
      raise APIConnectionError.new("The server couldn't be reached: #{e.message}", type: "connection")
    end

    def self.connect(uri)
      tcp = Socket.tcp(uri.host, uri.port, connect_timeout: CONNECT_TIMEOUT)
      return tcp unless uri.scheme == "https"

      tls = OpenSSL::SSL::SSLSocket.new(tcp, OpenSSL::SSL::SSLContext.new.tap(&:set_params))
      tls.hostname = uri.host
      tls.sync_close = true
      tls.connect
      tls
    end

    def initialize(io, uri, headers, keepalive)
      @io = io
      @keepalive = keepalive
      @lock = Mutex.new
      @buffer = +"".b
      upgrade(uri, headers)
    end

    # Reads the next text message. Answers pings, and sends a ping when the connection is quiet.
    #
    # @return [String]
    # @raise [Closed] when the connection closes or stays quiet past the keepalive
    def read
      message = +""
      loop do
        opcode, payload, final = read_frame
        case opcode
        when TEXT, CONTINUATION
          message << payload
          return message.force_encoding(Encoding::UTF_8) if final
        when PING then write_frame(PONG, payload)
        when CLOSE then raise Closed, "The server closed the connection."
        end
      end
    end

    # Sends a text message.
    def send_text(text)
      write_frame(TEXT, text.b)
    end

    def close
      write_frame(CLOSE, "")
    rescue Closed, *Http::CONNECTION_ERRORS
      nil
    ensure
      @io.close
    end

    private

    def upgrade(uri, headers)
      key = [SecureRandom.random_bytes(16)].pack("m0")
      lines = ["GET #{uri.request_uri} HTTP/1.1", "Host: #{uri.host}:#{uri.port}", "Upgrade: websocket",
        "Connection: Upgrade", "Sec-WebSocket-Key: #{key}", "Sec-WebSocket-Version: 13"]
      lines.concat(headers.map { |name, value| "#{name}: #{value}" })
      @io.write("#{lines.join("\r\n")}\r\n\r\n")
      status, response = read_response
      return if status == 101 && response["sec-websocket-accept"] == accept_for(key)

      raise_refusal(status, response)
    end

    def read_response
      head = read_until("\r\n\r\n").split("\r\n")
      status = head.shift.to_s[/\AHTTP\/1\.1 (\d{3})/, 1].to_i
      response = head.to_h do |line|
        name, value = line.split(":", 2)
        [name.downcase, value.to_s.strip]
      end
      [status, response]
    end

    def read_until(separator)
      fill until (index = @buffer.index(separator))
      @buffer.slice!(0, index + separator.bytesize).byteslice(0, index)
    end

    def raise_refusal(status, response)
      raise APIConnectionError.new("The server didn't open a WebSocket.", type: "connection") if status < 400 || status >= 500

      body = read_bytes(response.fetch("content-length", "0").to_i)
      @io.close
      raise APIStatusError.from_response(status: status, body: body, request_id: response["request-id"])
    end

    def accept_for(key)
      Digest::SHA1.base64digest(key + ACCEPT_SUFFIX)
    end

    def read_frame
      head = read_bytes(2)
      length = head.getbyte(1) & 0x7F
      length = read_bytes(2).unpack1("n") if length == 126
      length = read_bytes(8).unpack1("Q>") if length == 127
      [head.getbyte(0) & 0x0F, read_bytes(length), head.getbyte(0) & 0x80 != 0]
    end

    def read_bytes(count)
      fill while @buffer.bytesize < count
      @buffer.slice!(0, count)
    end

    def fill
      wait_readable
      @buffer << @io.readpartial(16_384)
    rescue IOError, SystemCallError, OpenSSL::SSL::SSLError
      raise Closed, "The connection dropped."
    end

    def wait_readable
      return if @io.respond_to?(:pending) && @io.pending.positive?
      return if IO.select([@io], nil, nil, @keepalive)

      write_frame(PING, "")
      raise Closed, "The server stopped answering." unless IO.select([@io], nil, nil, @keepalive)
    end

    def write_frame(opcode, payload)
      mask = SecureRandom.random_bytes(4)
      frame = [0x80 | opcode].pack("C") + encode_length(payload.bytesize) + mask + apply_mask(payload, mask)
      @lock.synchronize { @io.write(frame) }
    rescue IOError, SystemCallError, OpenSSL::SSL::SSLError
      raise Closed, "The connection dropped."
    end

    def encode_length(length)
      return [0x80 | length].pack("C") if length < 126
      return [0x80 | 126, length].pack("Cn") if length < 65_536

      [0x80 | 127, length].pack("CQ>")
    end

    def apply_mask(payload, mask)
      keys = mask.bytes
      payload.bytes.each_with_index.map { |byte, index| byte ^ keys[index % 4] }.pack("C*")
    end
  end
end
