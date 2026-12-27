# frozen_string_literal: true

require "json"

module Wardrik
  # The base of every error this gem raises.
  class Error < StandardError; end

  # A request that failed: the server answered an error, or it couldn't be reached.
  class APIError < Error
    # @return [Integer, nil] the HTTP status, or nil if the server wasn't reached
    attr_reader :status

    # @return [String] the API's error type, such as "not_found", or "connection" or "unknown"
    attr_reader :type

    # @return [String, nil] the response's request-id. Quote it when asking for help.
    attr_reader :request_id

    # @return [Hash, nil] the parsed error body
    attr_reader :body

    # @param message [String]
    # @param status [Integer, nil]
    # @param type [String]
    # @param request_id [String, nil]
    # @param body [Hash, nil]
    def initialize(message, status: nil, type: "unknown", request_id: nil, body: nil)
      super(message)
      @status = status
      @type = type
      @request_id = request_id
      @body = body
    end
  end

  # The server couldn't be reached, or the connection dropped.
  class APIConnectionError < APIError; end

  # The server didn't answer in time.
  class APITimeoutError < APIConnectionError; end

  # The server answered a status of 400 or above.
  class APIStatusError < APIError
    # @api private
    def self.from_response(status:, body:, request_id:)
      parsed = parse_body(body)
      error = parsed.is_a?(Hash) ? parsed["error"] : nil
      type = error.is_a?(Hash) ? error["type"].to_s : "unknown"
      message = error.is_a?(Hash) ? error["message"].to_s : "The server answered #{status}."
      klass = CLASSES.fetch(status) { (status >= 500) ? InternalServerError : APIStatusError }
      klass.new(message, status: status, type: type, request_id: request_id, body: parsed)
    end

    # @api private
    def self.parse_body(body)
      JSON.parse(body.to_s)
    rescue JSON::ParserError
      nil
    end
  end

  # 400: the input isn't valid. The message says what to fix. The API's error type is
  # `invalid_request`.
  class InvalidRequestError < APIStatusError; end

  # 401: no token, or one that isn't known or has expired. The API's error type is `unauthorized`.
  class UnauthorizedError < APIStatusError; end

  # 403: the token may not do this. The API's error type is `forbidden`.
  class ForbiddenError < APIStatusError; end

  # @api private
  BadRequestError = InvalidRequestError
  # @api private
  AuthenticationError = UnauthorizedError
  # @api private
  PermissionDeniedError = ForbiddenError

  # 404: the thing doesn't exist, or the token can't reach it.
  class NotFoundError < APIStatusError; end

  # 409: the request conflicts with what is there, such as an agent's name that is taken.
  class ConflictError < APIStatusError; end

  # 422: the server understood the input, but can't act on it.
  class UnprocessableEntityError < APIStatusError; end

  # 429: too many requests, or a budget is spent.
  class RateLimitError < APIStatusError; end

  # 500 and above: the server failed, or is starting or stopping.
  class InternalServerError < APIStatusError; end

  # 503: a part of the server, such as the store, is unavailable or busy. The client sends a request
  # again after the seconds in the `Retry-After` header, up to `max_retries` times, before it raises
  # this. The API's error type is `unavailable`.
  class UnavailableError < InternalServerError; end

  # The error class of each status. Other statuses of 500 and above are InternalServerError, and the
  # rest are APIStatusError.
  APIStatusError::CLASSES = {400 => InvalidRequestError, 401 => UnauthorizedError, 403 => ForbiddenError,
                             404 => NotFoundError, 409 => ConflictError, 422 => UnprocessableEntityError, 429 => RateLimitError,
                             503 => UnavailableError}.freeze

  # A tool asked the person a question with Tool#ask, which a tool can't do while it runs.
  class InputRequiredError < Error; end

  # A webhook request whose signature doesn't match its body.
  class SignatureError < Error; end
end
