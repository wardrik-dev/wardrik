# frozen_string_literal: true

require "json"

module Wardrik
  # A block that agents call, and how agents see it.
  #
  # @api private
  class BlockTool
    NAME = /\A[A-Za-z0-9_-]{1,55}\z/

    attr_reader :name

    def initialize(name, description:, input:, title:, read_only:, idempotent:, timeout:, max_result_bytes:, block:, open_world: false)
      raise ArgumentError, "A tool's name has 1 to 55 letters, digits, _ and -, not #{name.inspect}." unless NAME.match?(name.to_s)
      raise ArgumentError, "The tool #{name} needs a block." unless block

      @name = name.to_s
      @block = block
      @input = input.to_h { |key, schema| [key.to_s, schema] }
      @required = read_required(block)
      @takes_context = block.parameters.any? { |kind, param| param == :context && %i[key keyreq].include?(kind) }
      @description = build_description(description, title, {read_only:, idempotent:, open_world:}, timeout, max_result_bytes)
    end

    # The tool as MCP's `tools/list` gives it.
    def describe
      @description
    end

    # Runs the block, and returns MCP's `CallToolResult`. A failed call is a result too.
    def call(arguments, context)
      problems = check(arguments)
      return Result.failure(problems.join("\n")) unless problems.empty?

      Result.build(run(arguments, context), context)
    rescue => e
      Result.failure(e.message.empty? ? e.class.name : e.message)
    end

    private

    def read_required(block)
      names = block.parameters.filter_map { |kind, param| param.to_s if kind == :keyreq }
      names - ["context"]
    end

    def build_description(description, title, hints, timeout, max_result_bytes)
      limits = {"timeoutMs" => timeout && (timeout * 1000).round, "maxResultBytes" => max_result_bytes}.compact
      schema = {"type" => "object", "properties" => @input, "required" => @required, "additionalProperties" => false}
      {
        "name" => @name,
        "title" => title,
        "description" => description,
        "inputSchema" => schema,
        "annotations" => {"readOnlyHint" => hints[:read_only], "idempotentHint" => hints[:idempotent], "openWorldHint" => hints[:open_world]},
        "_meta" => limits.empty? ? nil : limits
      }.compact
    end

    def check(arguments)
      missing = (@required - arguments.keys).map { |key| "#{key}: Field required" }
      unknown = (arguments.keys - @input.keys).map { |key| "#{key}: Extra inputs are not permitted" }
      missing + unknown
    end

    def run(arguments, context)
      given = arguments.to_h { |key, value| [key.to_sym, value] }
      given[:context] = context if @takes_context
      @block.call(**given)
    end
  end
end
