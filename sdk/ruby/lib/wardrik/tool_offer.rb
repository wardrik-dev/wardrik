# frozen_string_literal: true

module Wardrik
  # A Wardrik::Tool class or instance, as the worker offers it.
  #
  # @api private
  class ToolOffer
    def initialize(tool)
      @tool = tool
      @sample = tool.is_a?(Class) ? tool.new : tool
      raise ArgumentError, "A tool's name has 1 to 55 letters, digits, _ and -, not #{name.inspect}." unless Tool::NAME.match?(name)
      raise ArgumentError, "The tool #{name} needs a description." unless @sample.description
    end

    def name = @sample.qualified_name

    def describe = @sample.describe

    def call(arguments, tool_call)
      instance = @tool.is_a?(Class) ? @tool.new : @tool
      instance.answer(arguments, tool_call)
    end
  end
end
