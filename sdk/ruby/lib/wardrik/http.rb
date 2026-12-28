# frozen_string_literal: true

require "json"
require "net/http"
require "openssl"
require "uri"

module Wardrik
  # Sends requests to one server with one bearer token, and, for an app token, the person it acts
  # for. Uses Net::HTTP from the standard library.
  #
  # @api private
  class Http
    CONNECTION_ERRORS = [SocketError, SystemCallError, IOError, EOFError, OpenSSL::SSL::SSLError, Net::HTTPBadResponse].freeze

    # The longest `Retry-After`, in seconds, that a request waits before it's sent again.
    LONGEST_RETRY_AFTER = 60

    attr_reader :url

    def initialize(url:, token:, user:, timeout:, stream_timeout:, max_retries: 2)
      @url = url.sub(%r{/+\z}, "")
      @token = token
      @user = user
      @timeout = timeout
      @stream_timeout = stream_timeout
      @max_retries = max_retries
    end

    # Sends `method` to `path`, and returns the parsed JSON body, or nil if it's empty. A `503`
    # with a `Retry-After` of at most a minute is sent again after that many seconds, up to
    # `max_retries` times.
    def request_json(method, path, query: {}, body: nil)
      uri = address(path, query)
      response = send_request(method, uri, body, @max_retries)
      raise_status(response, response.body) if response.code.to_i >= 400

      response.body.to_s.empty? ? nil : JSON.parse(response.body)
    end

    # Opens the server-sent event stream at `path`, and yields each SSE::Message until the server
    # closes it.
    def stream_messages(path, query: {}, last_event_id: nil, &block)
      uri = address(path, query)
      request = build_request("GET", uri, nil)
      request["accept"] = "text/event-stream"
      request["last-event-id"] = last_event_id if last_event_id
      start(uri, @stream_timeout) do |http|
        http.request(request) { |response| read_stream(response, &block) }
      end
    end

    # Sends GET to `path`, parses each line of JSON that the answer holds, and yields the parsed
    # value as soon as the line arrives. The answer's last line, `{"end": true}`, says that the
    # answer is whole, so the method doesn't yield it.
    #
    # @raise [Wardrik::APIConnectionError] if the answer ends before that line
    def read_lines(path, query: {})
      uri = address(path, query)
      request = build_request("GET", uri, nil)
      request["accept"] = "application/x-ndjson"
      ended = false
      start(uri, @stream_timeout) do |http|
        http.request(request) do |response|
          raise_status(response, response.read_body) if response.code.to_i >= 400

          rest = +""
          response.read_body do |chunk|
            rest << chunk
            *complete, rest = rest.split("\n", -1)
            complete.reject(&:empty?).each do |text|
              line = JSON.parse(text)
              (line == {"end" => true}) ? ended = true : yield(line)
            end
          end
        end
      end
      raise APIConnectionError.new("The answer to GET #{path} ended before its last line.", type: "connection") unless ended
    end

    private

    def send_request(method, uri, body, retries)
      request = build_request(method, uri, body)
      response = start(uri, @timeout) { |http| http.request(request) }
      wait = retry_after(response)
      return response if retries.zero? || wait.nil?

      sleep(wait)
      send_request(method, uri, body, retries - 1)
    end

    def retry_after(response)
      return unless response.code.to_i == 503

      seconds = Integer(response["retry-after"].to_s, exception: false)
      seconds if seconds&.between?(0, LONGEST_RETRY_AFTER)
    end

    def read_stream(response)
      raise_status(response, response.read_body) if response.code.to_i >= 400

      parser = SSE.new
      response.read_body do |chunk|
        parser.feed(chunk) { |message| yield message }
      end
    end

    def start(uri, read_timeout, &block)
      options = {use_ssl: uri.scheme == "https", open_timeout: 10, read_timeout: read_timeout, write_timeout: @timeout}
      Net::HTTP.start(uri.host, uri.port, **options, &block)
    rescue Net::OpenTimeout, Net::ReadTimeout, Net::WriteTimeout => e
      raise APITimeoutError.new("The server didn't answer in time: #{e.message}", type: "timeout")
    rescue *CONNECTION_ERRORS => e
      raise APIConnectionError.new("The server couldn't be reached: #{e.message}", type: "connection")
    end

    def build_request(method, uri, body)
      request = Net::HTTPGenericRequest.new(method.upcase, !body.nil?, method.upcase != "HEAD", uri.request_uri)
      request["authorization"] = "Bearer #{@token}"
      request["user-agent"] = "wardrik-ruby/#{VERSION}"
      request["accept"] = "application/json"
      request["wardrik-user"] = @user if @user
      return request if body.nil?

      request["content-type"] = "application/json"
      request.body = JSON.generate(body)
      request
    end

    def address(path, query)
      pairs = query.flat_map do |key, value|
        Array(value).map { |one| [key.to_s, one.to_s] }
      end
      search = pairs.empty? ? "" : "?#{URI.encode_www_form(pairs)}"
      URI("#{@url}#{path}#{search}")
    end

    def raise_status(response, body)
      raise APIStatusError.from_response(status: response.code.to_i, body: body, request_id: response["request-id"])
    end
  end
end
