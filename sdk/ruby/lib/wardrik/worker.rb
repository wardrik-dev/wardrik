# frozen_string_literal: true

require "json"

module Wardrik
  # Answers agents' calls to this process's tools.
  #
  # A worker is an MCP server that connects to the server, which is the MCP client. The messages
  # are JSON-RPC 2.0, one to each text message of the WebSocket at `GET /v1/workers`. Each call
  # runs in a thread of its own, so a slow tool doesn't hold up others.
  #
  # @api private
  class Worker
    PROTOCOL_VERSION = "2025-06-18"
    METHOD_NOT_FOUND = -32_601
    INVALID_PARAMS = -32_602
    FIRST_DELAY = 0.5
    LAST_DELAY = 30.0
    KEEPALIVE = 15.0

    def initialize(name)
      @name = name
      @tools = {}
      @session = nil
      @lock = Mutex.new
    end

    # Adds a tool, in place of any other with its name. An open connection offers it too.
    def add(tool)
      session = @lock.synchronize do
        @tools[tool.name] = tool
        @session
      end
      session&.announce
    end

    # Answers calls until the thread is killed or the process stops. Reconnects after a drop.
    #
    # @raise [Wardrik::APIStatusError] if the server refuses the connection, such as for a revoked token
    def work(url:, token:)
      delay = FIRST_DELAY
      loop do
        started = monotonic_now
        serve(url, token)
      rescue WebSocket::Closed, APIConnectionError, APIStatusError => e
        raise if e.is_a?(APIStatusError) && e.status < 500

        delay = FIRST_DELAY if monotonic_now - started > LAST_DELAY
        sleep(delay)
        delay = [delay * 2, LAST_DELAY].min
      end
    end

    private

    def serve(url, token)
      socket = WebSocket.open("#{url}/v1/workers", headers: {"Authorization" => "Bearer #{token}", "User-Agent" => "wardrik-ruby/#{VERSION}"}, keepalive: KEEPALIVE)
      session = Session.new(socket, @name, -> { @lock.synchronize { @tools.dup } })
      @lock.synchronize { @session = session }
      loop { session.receive(JSON.parse(socket.read)) }
    ensure
      @lock.synchronize { @session = nil }
      session&.cancel_all
      socket&.close
    end

    def monotonic_now
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    # One connection, and the calls it is answering.
    #
    # @api private
    class Session
      def initialize(socket, name, read_tools)
        @socket = socket
        @name = name
        @read_tools = read_tools
        @calls = {}
        @lock = Mutex.new
      end

      def receive(message)
        id = message["id"]
        params = message["params"] || {}
        case message["method"]
        when "initialize" then send_result(id, describe)
        when "ping" then send_result(id, {})
        when "tools/list" then send_result(id, {"tools" => @read_tools.call.values.map(&:describe)})
        when "tools/call" then start_call(id, params)
        when "notifications/cancelled" then cancel(params["requestId"])
        else
          send_error(id, METHOD_NOT_FOUND, "Method not found") if id && message["method"]
        end
      end

      def announce
        deliver({"method" => "notifications/tools/list_changed"})
      end

      def cancel_all
        @lock.synchronize { @calls.keys }.each { |id| cancel(id) }
      end

      private

      def describe
        {
          "protocolVersion" => PROTOCOL_VERSION,
          "capabilities" => {"tools" => {"listChanged" => true}},
          "serverInfo" => {"name" => @name, "version" => VERSION}
        }
      end

      def start_call(id, params)
        tool = @read_tools.call[params["name"]]
        return send_error(id, INVALID_PARAMS, "There is no tool #{params["name"]}") unless tool

        meta = params["_meta"] || {}
        context = ToolContext.new(agent: meta["agent"], run: meta["run"], idempotency_key: meta["idempotencyKey"])
        @lock.synchronize { @calls[id] = context }
        Thread.new { answer(id, tool, params["arguments"] || {}, context) }
      end

      def answer(id, tool, arguments, context)
        result = tool.call(arguments, context)
        send_result(id, result) unless context.cancelled?
      ensure
        @lock.synchronize { @calls.delete(id) }
      end

      def cancel(id)
        @lock.synchronize { @calls.delete(id) }&.cancel
      end

      def send_result(id, result)
        deliver({"id" => id, "result" => result})
      end

      def send_error(id, code, message)
        deliver({"id" => id, "error" => {"code" => code, "message" => message}})
      end

      def deliver(message)
        @socket.send_text(JSON.generate({"jsonrpc" => "2.0"}.merge(message)))
      rescue WebSocket::Closed
        nil
      end
    end
  end
end
