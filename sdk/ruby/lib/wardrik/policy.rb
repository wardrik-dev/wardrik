# frozen_string_literal: true

module Wardrik
  # An app policy: a class that decides how a person is asked about calls that your app doesn't
  # run, such as the calls to an MCP server's tools. Agents never get it as a tool.
  #
  #   class SubscriberDeletion < Wardrik::Policy
  #     def execute(subscriber_ids:, **)
  #       confirm "You are about to delete #{subscriber_ids.size} subscribers. Are you sure?", phrase: "DO IT!"
  #     end
  #   end
  #
  #   Wardrik.configure do |config|
  #     config.policies = {"crm/delete_subscriber" => SubscriberDeletion}
  #   end
  #
  # Each key is the pattern of the calls that the policy decides, in the tool names of the agent's
  # policy, such as `crm/delete_*`. When the agent's policy holds a matching call for a person, the
  # deployment calls the app policy with the held call's arguments. ToolCall#name is the held call's
  # name, and ToolCall#metadata, #agent and #user are the held call's.
  #
  # The app policy answers in the same ways as a tool:
  #
  # 1. #confirm sets what the person reads. With `phrase:`, the person must type the phrase.
  # 2. #deny refuses the call. The model reads the reason.
  # 3. Anything else, such as returning from `execute`, keeps the ask that the agent's policy set.
  #
  # An app policy can't let a call run: it only decides calls that the agent's policy already holds
  # for a person. If no worker that serves it answers, the person gets the plain ask, and a refusal
  # is lost. Put a limit that must always hold in the agent's policy, under `deny`.
  #
  # `execute` gets every argument of the held call, so take `**` beside the arguments that it reads.
  # An exception that `execute` raises refuses the call.
  class Policy < Tool
    class << self
      # Binds each policy class to the patterns that name it in `policies`.
      #
      #   Wardrik::Policy.bind("crm/delete_*" => Deletion, "crm/merge_*" => Deletion)
      #   # => [#<Deletion patterns=["crm/delete_*", "crm/merge_*"]>]
      #
      # @param policies [Hash{String => Class}] the policy classes, by pattern
      # @return [Array<Wardrik::Policy>]
      # @api private
      def bind(policies)
        policies
          .group_by { |_pattern, policy| policy }
          .map { |policy, pairs| policy.new(pairs.map { |pattern, _policy| pattern.to_s }) }
      end

      # @api private
      def list_offerable = []
    end

    # @return [Array<String>] the patterns of the calls that the policy decides
    attr_reader :patterns

    # @param patterns [Array<String>] the patterns of the calls that the policy decides
    def initialize(patterns = [])
      super()
      @patterns = patterns.map(&:to_s).freeze
    end

    # @return [String] the description of the class, or else the patterns the policy decides
    def description = super || "Decides how a person is asked about #{patterns.join(", ")}."

    # Keeps the ask that the agent's policy set. Override it, or add a ::before_execute hook, to
    # call #confirm or #deny.
    #
    # @return [nil]
    def execute(**) = nil

    # @return [Hash] a schema that takes any arguments, since the policy gets the held call's
    def parameters_schema = {"type" => "object"}

    # @api private
    def describe
      described = super
      meta = (described["_meta"] || {}).merge("policy" => patterns)
      described.merge("_meta" => meta)
    end

    # @return [String]
    def inspect = "#<#{self.class.name} patterns=#{patterns.inspect}>"
  end
end
