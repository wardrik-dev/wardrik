# frozen_string_literal: true

require "base64"
require "json"
require "openssl"

module Wardrik
  # A Rack app that answers agents' calls to the client's tools, one signed HTTP request from the
  # server at a time. Client#handler returns one.
  #
  # Each request carries one JSON-RPC message, with a Standard Webhooks signature: the
  # `webhook-signature` header holds `v1,<base64>` for one or more secrets, separated by spaces,
  # each the HMAC-SHA256 of `<webhook-id>.<webhook-timestamp>.<body>`. The handler answers a request
  # that one of its secrets signed in the last five minutes, and refuses any other with `401`.
  #
  # The handler reads the request's body from the start, even after other middleware has read it,
  # such as for a form's `_method`. Each call runs in the thread of its request.
  # Wardrik::ToolCall#cancelled? stays false: if the server stops waiting, it closes the connection.
  class Handler
    # Seconds between the request's signature and now, either way, that the handler accepts.
    TOLERANCE = 5 * 60

    # @param name [String] the worker's name, which `initialize` answers with
    # @param read_tools [#call] returns the tools, by name, for each request
    # @param secret [String, Array<String>, nil] the secret that the server signs each request
    #   with, which starts with `whsec_`, or several while you rotate it. Defaults to
    #   `ENV["WARDRIK_WORKER_SECRET"]`.
    # @param logger [Logger, nil]
    # @raise [ArgumentError] without a secret
    # @api private
    def initialize(name, read_tools, secret: nil, logger: nil)
      secrets = Array(secret || ENV["WARDRIK_WORKER_SECRET"])
      raise ArgumentError, "A worker secret is needed: pass secret:, or set WARDRIK_WORKER_SECRET." if secrets.empty?

      @name = name
      @read_tools = read_tools
      @logger = logger
      @keys = secrets.map { |each| Handler.read_key(each) }
    end

    # Answers one Rack request.
    #
    # @param env [Hash] the Rack environment
    # @return [Array(Integer, Hash, Array<String>)]
    def call(env)
      return [405, {"allow" => "POST"}, []] unless env["REQUEST_METHOD"] == "POST"

      body = read_body(env["rack.input"])
      problem = verify(env, body)
      return [401, {"content-type" => "text/plain"}, [problem]] if problem

      message, error = Handler.read_message(body)
      return respond(400, {"jsonrpc" => "2.0", "id" => nil, "error" => error}) if error

      answer = Worker::Dispatcher.new(@name, @read_tools, logger: @logger).handle(message)
      answer ? respond(200, answer) : [202, {}, []]
    end

    # @api private
    def self.read_key(secret)
      secret.start_with?("whsec_") ? Base64.strict_decode64(secret.delete_prefix("whsec_")) : secret
    end

    # @api private
    def self.read_message(body)
      parsed = JSON.parse(body)
      return [nil, {"code" => -32_600, "message" => "Invalid Request"}] unless parsed.is_a?(Hash) && parsed["jsonrpc"] == "2.0"

      [parsed, nil]
    rescue JSON::ParserError
      [nil, {"code" => -32_700, "message" => "Parse error"}]
    end

    # @return [String] the handler's name, never its secrets
    def inspect = "#<#{self.class} name=#{@name.inspect}>"

    private

    def verify(env, body)
      id, timestamp, signatures = env.values_at("HTTP_WEBHOOK_ID", "HTTP_WEBHOOK_TIMESTAMP", "HTTP_WEBHOOK_SIGNATURE")
      return "The request has no webhook-id, webhook-timestamp or webhook-signature header." if [id, timestamp, signatures].any? { |each| each.to_s.empty? }
      return "The request's webhook-timestamp isn't within five minutes of now." unless recent?(timestamp)

      signed = "#{id}.#{timestamp}.#{body}"
      expected = @keys.map { |key| "v1,#{Base64.strict_encode64(OpenSSL::HMAC.digest("SHA256", key, signed))}" }
      sent = signatures.split(" ")
      return if expected.product(sent).any? { |want, got| OpenSSL.secure_compare(want, got) }

      "The request's webhook-signature doesn't match its body with any of the worker's secrets."
    end

    def read_body(input)
      return "" unless input

      input.rewind if input.respond_to?(:rewind)
      input.read.to_s
    end

    def recent?(timestamp)
      timestamp.match?(/\A\d+\z/) && (Time.now.to_i - timestamp.to_i).abs <= TOLERANCE
    end

    def respond(status, message)
      [status, {"content-type" => "application/json"}, [JSON.generate(message)]]
    end
  end
end
