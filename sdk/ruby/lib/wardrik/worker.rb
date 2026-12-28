# frozen_string_literal: true

require "json"

module Wardrik
  # Answers agents' calls to this process's tools.
  #
  # A worker is an MCP server, and the server is the MCP client. The messages are JSON-RPC 2.0,
  # and a Dispatcher answers each one. #work brings them over the WebSocket at `GET /v1/workers`,
  # one to each text message, and Wardrik::Handler brings them as signed HTTP requests.
  #
  # @api private
  class Worker
    PROTOCOL_VERSION = "2025-06-18"
    METHOD_NOT_FOUND = -32_601
    INVALID_PARAMS = -32_602
    FIRST_DELAY = 0.5
    LAST_DELAY = 10.0
    RESET_AFTER = 30.0
    KEEPALIVE = 15.0
    DRAINED = "drained"

    def initialize(name, logger: nil)
      @name = name
      @logger = logger
      @tools = {}
      @session = nil
      @stopping = false
      @lock = Mutex.new
    end

    # @return [Array<String>] the names of the tools it offers
    def tool_names = @lock.synchronize { @tools.keys }

    # @return [Hash{String => Wardrik::ToolOffer}] the tools it offers, by name
    def tools = @lock.synchronize { @tools.dup }

    # @return [String] its name as an MCP server
    attr_reader :name

    # Adds a tool, in place of any other with its name. An open connection offers it too.
    def add(tool)
      session = @lock.synchronize do
        @tools[tool.name] = tool
        @session
      end
      session&.announce
    end

    # Removes every tool.
    def clear
      session = @lock.synchronize do
        @tools.clear
        @session
      end
      session&.announce
    end

    # Answers calls until the thread is killed or the process stops. Reconnects after a drop.
    #
    # @raise [Wardrik::APIStatusError] if the server refuses the connection, such as for a revoked token
    def work(url:, token:)
      @lock.synchronize { @stopping = false }
      delay = FIRST_DELAY
      until stopping?
        started = monotonic_now
        begin
          serve(url, token)
        rescue WebSocket::Closed, APIConnectionError, APIStatusError => e
          raise if e.is_a?(APIStatusError) && e.status < 500
          break if stopping?

          delay = FIRST_DELAY if monotonic_now - started > RESET_AFTER
          wait = Worker.jitter(delay)
          log(:warn) { "Lost the connection to #{url} (#{e.message}). Connecting again in #{wait.round(2)} s." }
          sleep(wait)
          delay = [delay * 2, LAST_DELAY].min
        end
      end
      log(:info) { "Stopped." }
    end

    # Returns a random wait between 0 and `delay` seconds, so that workers that lost their
    # connections together don't all connect again at the same moment.
    def self.jitter(delay) = rand * delay

    # Stops #work: it lists no tools, so the server sends it no new calls, answers no new calls,
    # waits up to `timeout` seconds for the calls that are running, then closes the connection.
    def stop(timeout:)
      session = @lock.synchronize do
        @stopping = true
        @session
      end
      return unless session

      log(:info) { "Stopping: waiting up to #{timeout.to_f} s for #{session.running} running calls." }
      session.drain(timeout.to_f)
      session.close
    end

    private

    def serve(url, token)
      socket = WebSocket.open("#{url}/v1/workers", headers: {"Authorization" => "Bearer #{token}", "User-Agent" => "wardrik-ruby/#{VERSION}"}, keepalive: KEEPALIVE)
      session = Session.new(socket, @name, -> { @lock.synchronize { @tools.dup } }, logger: @logger)
      @lock.synchronize { @session = session }
      log(:info) { "Connected to #{url}, offering #{tool_names.join(", ")}." }
      loop { session.receive(JSON.parse(socket.read)) }
    ensure
      @lock.synchronize { @session = nil }
      session&.cancel_all
      socket&.close
    end

    def stopping? = @lock.synchronize { @stopping }

    def log(level, &) = @logger&.public_send(level, &)

    def monotonic_now
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    # The tools as one carrier offers them, and the calls it is answering. #handle answers one
    # JSON-RPC message. The socket and Wardrik::Handler both bring their messages here.
    #
    # @api private
    class Dispatcher
      def initialize(name, read_tools, logger: nil)
        @name = name
        @read_tools = read_tools
        @logger = logger
        @calls = {}
        @closing = false
        @lock = Mutex.new
      end

      def running = @lock.synchronize { @calls.size }

      def closing? = @lock.synchronize { @closing }

      # Lists no tools and takes no new calls.
      def close
        @lock.synchronize { @closing = true }
      end

      # Returns the answer to `message`, or nil for a message that has none, such as a
      # notification or a call that was cancelled. A call runs in the caller's thread.
      def handle(message)
        id = message["id"]
        params = message["params"] || {}
        case message["method"]
        when "initialize" then result(id, describe)
        when "ping" then result(id, {})
        when "tools/list" then result(id, {"tools" => closing? ? [] : @read_tools.call.values.map(&:describe)})
        when "tools/call" then call(id, params)
        when "notifications/cancelled" then cancel(params["requestId"])
        when String then error(id, METHOD_NOT_FOUND, "Method not found") if id
        end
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

      def call(id, params)
        tool = @read_tools.call[params["name"]]
        return error(id, INVALID_PARAMS, "There is no tool #{params["name"]}") unless tool
        return error(id, INVALID_PARAMS, "The worker is stopping, so it takes no new calls") if @lock.synchronize { @closing }

        context = build_context(params)
        @lock.synchronize { @calls[id] = context }
        answer(id, tool, params["arguments"] || {}, context)
      ensure
        @lock.synchronize { @calls.delete(id) }
      end

      def build_context(params)
        meta = params["_meta"] || {}
        ToolCall.new(id: meta["idempotencyKey"], name: meta.fetch("tool", params["name"]), arguments: params["arguments"] || {}, agent: meta["agent"], run: meta["run"],
          conversation: meta["conversation"], user: meta["principal"], metadata: read_metadata(meta), confirmed: meta["confirmed"] == true)
      end

      def read_metadata(meta)
        meta["metadata"].is_a?(Hash) ? meta["metadata"] : {}
      end

      def answer(id, tool, arguments, context)
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        outcome = tool.call(arguments, context)
        report(context, outcome, Process.clock_gettime(Process::CLOCK_MONOTONIC) - started)
        result(id, outcome) unless context.cancelled?
      end

      def report(context, result, seconds)
        milliseconds = (seconds * 1000).round
        if result.dig("_meta", "confirmation")
          @logger&.info { "#{context.name} waits for a person to confirm it." }
        elsif result["isError"]
          @logger&.warn { "#{context.name} failed in #{milliseconds} ms: #{result.dig("content", 0, "text")}" }
        else
          @logger&.info { "#{context.name} answered in #{milliseconds} ms." }
        end
      end

      def cancel(id)
        @lock.synchronize { @calls.delete(id) }&.cancel
        nil
      end

      def result(id, result) = {"jsonrpc" => "2.0", "id" => id, "result" => result}

      def error(id, code, message) = {"jsonrpc" => "2.0", "id" => id, "error" => {"code" => code, "message" => message}}
    end

    # One connection, and the calls it is answering. Each message is answered in a thread of its
    # own, so a slow tool doesn't hold up others.
    #
    # @api private
    class Session
      def initialize(socket, name, read_tools, logger: nil)
        @socket = socket
        @dispatcher = Dispatcher.new(name, read_tools, logger: logger)
        @threads = {}
        @drained = Queue.new
        @lock = Mutex.new
      end

      def running = @dispatcher.running

      # Lists no tools, and waits until the server sends no more calls: the server answers the
      # `ping` sent after the empty list once it has sent its last call. Then waits for the running
      # calls. It waits `timeout` seconds at most in all.
      def drain(timeout)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
        @drained.clear
        @dispatcher.close
        announce
        @drained.pop(timeout: timeout)
        @lock.synchronize { @threads.keys }.each do |thread|
          thread.join([deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC), 0].max)
        end
      end

      def close
        @socket.close
      end

      def receive(message)
        return @drained << true if message["id"] == DRAINED && !message.key?("method")

        @lock.synchronize do
          thread = Thread.new do
            answer = @dispatcher.handle(message)
            deliver(answer) if answer
            deliver({"jsonrpc" => "2.0", "id" => DRAINED, "method" => "ping"}) if message["method"] == "tools/list" && @dispatcher.closing?
          ensure
            @lock.synchronize { @threads.delete(Thread.current) }
          end
          @threads[thread] = true
        end
      end

      def announce
        deliver({"jsonrpc" => "2.0", "method" => "notifications/tools/list_changed"})
      end

      def cancel_all = @dispatcher.cancel_all

      private

      def deliver(message)
        @socket.send_text(JSON.generate(message))
      rescue WebSocket::Closed
        nil
      end
    end
  end
end
