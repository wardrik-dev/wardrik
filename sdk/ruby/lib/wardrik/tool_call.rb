# frozen_string_literal: true

module Wardrik
  # One call of a tool: what the model asked for, and what the server says about it. The model
  # doesn't see it.
  #
  # Inside a Wardrik::Tool, read it with #context, or take it as the `tool_call:` keyword of
  # `execute`. A block given to Client#tool takes it as `context:`.
  class ToolCall
    # @return [String, nil] the call's ID. The server keeps it when it runs the call again, so it is
    #   also the call's idempotency key.
    attr_reader :id

    # @return [String] the tool's name, or, in a Wardrik::Policy, the name of the call that it decides,
    #   such as "crm/delete_subscriber"
    attr_reader :name

    # @return [Hash{String => Object}] the arguments the model gave
    attr_reader :arguments

    # @return [String, nil] the calling agent's ID. The server sets it, never the model.
    attr_reader :agent

    # @return [String, nil] the run that the call is part of
    attr_reader :run

    # @return [String, nil] the conversation that the call is part of, or nil for the agent's main
    #   conversation
    attr_reader :conversation

    # @return [String, nil] the person that the call acts for. A worker that runs with an app token
    #   gets the ID that your app names with Client#as, such as "cust_42". A worker that runs with a
    #   user: token gets the whole ID, such as "acme/@ana".
    attr_reader :user

    # @return [Hash{Symbol => Object}] the metadata your app attached to the message that started
    #   the run, frozen. Empty when it attached none.
    #
    #   agent.ask("Refund order A1.", metadata: {account_id: 7})
    attr_reader :metadata

    # @return [Float, nil] the call's cost in US dollars, the sum of every #cost report
    attr_reader :cost_usd

    # @return [Array<String>] the labels that the call put on its result with #label
    attr_reader :labels

    # @param id [String, nil]
    # @param name [String]
    # @param arguments [Hash]
    # @param agent [String, nil]
    # @param run [String, nil]
    # @param conversation [String, nil]
    # @param user [String, nil]
    # @param metadata [Hash]
    # @param confirmed [Boolean]
    def initialize(id: nil, name: nil, arguments: {}, agent: nil, run: nil, conversation: nil, user: nil, metadata: {}, confirmed: false)
      @id = id
      @name = name
      @arguments = arguments
      @agent = agent
      @run = run
      @conversation = conversation
      @user = user
      @metadata = ToolCall.symbolize(metadata || {})
      @confirmed = confirmed
      @cancelled = false
      @cost_usd = nil
      @labels = []
    end

    # @api private
    def self.symbolize(value)
      case value
      when Hash then value.to_h { |key, each| [key.to_sym, symbolize(each)] }.freeze
      when Array then value.map { |each| symbolize(each) }.freeze
      else value
      end
    end

    # Says whether a person approved the call's Tool#confirm, so the call runs again.
    #
    # @return [Boolean]
    def confirmed? = @confirmed

    # @return [Logger] the gem's logger: `Rails.logger` in a Rails app
    def logger = Wardrik.logger

    # The call's fields, for a log line or an error report's context. The arguments are left out,
    # since they can hold what a person typed.
    #
    # @return [Hash{Symbol => Object}]
    def to_h
      {id:, name:, agent:, conversation:, run:, user:, confirmed: confirmed?, metadata:}
    end

    # @return [String, nil] the same as #id. Pass it to whatever the tool changes, so a call that
    #   runs again has no further effect.
    def idempotency_key = id

    # Reports what the call cost, in US dollars. Each report adds to the call's total, and the
    # total counts toward the agent's budget.
    #
    # @param usd [Numeric] at least 0
    # @return [Float] the call's total so far
    # @raise [ArgumentError] for an amount that is negative or isn't finite
    def cost(usd)
      raise ArgumentError, "A cost is a number of US dollars, at least 0, not #{usd.inspect}." unless usd.is_a?(Numeric) && usd.finite? && usd >= 0

      @cost_usd = (@cost_usd || 0.0) + usd
    end

    # Labels the call's result, such as `"outside"` for content from strangers. A block given to
    # Client#tool calls it on `context:`. Inside a Wardrik::Tool, call Tool#label.
    #
    # @param name [String]
    # @return [Array<String>] the call's labels so far
    def label(name)
      @labels |= [name.to_s]
    end

    # Says whether the server stopped waiting for the call. A long tool can check it and stop. It
    # stays false for a call that comes through Wardrik::Handler.
    #
    # @return [Boolean]
    def cancelled? = @cancelled

    # @api private
    def cancel
      @cancelled = true
    end
  end

  # The call object a block given to Client#tool takes as `context:`.
  ToolContext = ToolCall

  # Turns what a tool returns into MCP's `CallToolResult`.
  #
  # @api private
  module Result
    module_function

    def build(value, tool_call)
      measure(encode(value), tool_call)
    end

    def measure(result, tool_call)
      meta = {"costUsd" => tool_call.cost_usd, "labels" => tool_call.labels.empty? ? nil : tool_call.labels}.compact
      return result if meta.empty?

      result.merge("_meta" => (result["_meta"] || {}).merge(meta))
    end

    def failure(message)
      {"isError" => true, "content" => [{"type" => "text", "text" => message}]}
    end

    def encode(value)
      case value
      when nil then {"content" => []}
      when String then text(value)
      when Hash, Array then structured(JSON.parse(JSON.generate(value)))
      else text(value.to_s)
      end
    end

    def structured(plain)
      result = text(JSON.generate(plain))
      plain.is_a?(Hash) ? result.merge("structuredContent" => plain) : result
    end

    def text(value) = {"content" => [{"type" => "text", "text" => value}]}
  end
end
