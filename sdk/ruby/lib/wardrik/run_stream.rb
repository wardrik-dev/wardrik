# frozen_string_literal: true

module Wardrik
  # The events of one run, from the message that starts it until the run ends or waits for a
  # person. Returned by Agent#stream and Agent#follow.
  #
  #   stream = client.agent("support").stream("Where is order 1042?")
  #   stream.text.each { |delta| print delta }
  #   stream.reply.status  # => "completed" or "waiting"
  #
  # - #each yields every event of the run, such as message deltas, tool calls and the run's end.
  # - #text yields only the text of the answer as soon as it arrives.
  # - #reply reads what is left of the run and returns how it ended.
  # - A stream can be iterated once. Save #run and #cursor to follow the run again later, for
  #   example after a person approves a call or after a dropped connection.
  class RunStream
    include Enumerable

    STATUSES = {"wardrik.run.completed" => "completed", "wardrik.run.failed" => "failed",
                "wardrik.run.cancelled" => "cancelled", "wardrik.run.interrupted" => "waiting"}.freeze

    # @return [String, nil] the ID of the message the run answers, or nil for a followed run
    attr_reader :message

    # @return [String, nil] the run's ID, once the run has started
    attr_reader :run

    # @api private
    def initialize(events, message: nil, run: nil)
      @events = events
      @message = message
      @run = run
      @text = nil
      @reply = nil
    end

    # @return [String, nil] the cursor after the last event read. Pass it as `after:` to Agent#follow.
    def cursor = @events.cursor

    # Yields each event of the run until the run ends or waits for a person.
    # @yieldparam event [Wardrik::Record]
    def each
      return enum_for(:each) unless block_given?
      return if @reply

      @events.each do |event|
        next unless take?(event)

        yield event
        @reply = build_reply(event)
        break if @reply
      end
    end

    # Returns an Enumerator of the answer's text, a piece at a time while the run writes it. Iterating
    # it reads the run's events, so read #reply afterwards for how the run ended.
    #
    # @return [Enumerator<String>]
    def text
      Enumerator.new do |yielder|
        each { |event| yielder << event.data.delta if event.type == "wardrik.message.delta" }
      end
    end

    # Yields each piece of the answer's text as the run writes it.
    # @yieldparam delta [String]
    def each_text(&block) = text.each(&block)

    # Reads the rest of the run, and returns how it ended.
    # @return [Wardrik::Reply]
    def reply
      each { nil } unless @reply
      @reply || raise(APIConnectionError.new("The stream ended before the run did.", type: "connection"))
    end

    private

    def take?(event)
      return start(event) if @run.nil?

      run_of(event) == @run || event.type == "wardrik.agent.started"
    end

    def start(event)
      return true if event.type == "wardrik.message.created" && event.dig(:data, :message, :id) == @message
      return false unless event.type == "wardrik.run.started" && Array(event.dig(:data, :run, :message_ids)).include?(@message)

      @run = event.dig(:data, :run, :id)
      true
    end

    def run_of(event) = event["traceparent"].to_s.split("-")[1]

    def build_reply(event)
      @text = read_text(event) if event.type == "wardrik.message.completed"
      return nil unless STATUSES.key?(event.type) && run_of(event) == @run

      fields = {status: STATUSES.fetch(event.type), message: @message, run: @run, text: nil, interrupts: [], error: nil}
      Reply.new(**fields.merge(ending(event)))
    end

    def ending(event)
      case event.type
      when "wardrik.run.completed" then {text: @text}
      when "wardrik.run.interrupted" then {interrupts: event.dig(:data, :interrupts) || []}
      when "wardrik.run.failed" then {error: event.dig(:data, :error, :message)}
      else {}
      end
    end

    def read_text(event)
      parts = event.dig(:data, :message, :parts) || []
      parts.select { |part| part.type == "text" }.map { |part| part.content.to_s }.join
    end
  end
end
