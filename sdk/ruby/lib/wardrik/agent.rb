# frozen_string_literal: true

require "securerandom"

module Wardrik
  # What Agent#reply returns.
  #
  # - A completed reply has the `text` of the agent's answer.
  # - A waiting reply has the `interrupts` the run waits for. Approve or deny each one with
  #   Agent#approve or Agent#deny.
  # - A failed reply has the `error` message.
  #
  # @!attribute [r] status
  #   @return [String] "completed", "waiting", "failed" or "cancelled"
  # @!attribute [r] message
  #   @return [String] the ID of the message the run answered
  # @!attribute [r] run
  #   @return [String, nil] the run's ID
  # @!attribute [r] text
  #   @return [String, nil] the answer's text
  # @!attribute [r] interrupts
  #   @return [Array<Wardrik::Record>] the calls that wait for a person
  # @!attribute [r] error
  #   @return [String, nil] why the run failed
  Reply = Data.define(:status, :message, :run, :text, :interrupts, :error) do
    # @return [Boolean]
    def completed? = status == "completed"

    # @return [Boolean]
    def waiting? = status == "waiting"

    # @return [Boolean]
    def failed? = status == "failed"

    # @return [Boolean]
    def cancelled? = status == "cancelled"
  end

  # An agent, or one of its conversations. Returned by Client#agent, which makes no request.
  #
  #   agent = client.agent("support")
  #   reply = agent.reply("Where is order 1042?")
  #   puts reply.text if reply.completed?
  #
  # - Most methods make one request, to the `agent.*` operation of the same name, such as #read,
  #   #ask, #approve and #deny.
  # - #stream and #reply also follow the run that answers a message.
  # - Methods that can act on a conversation act on #conversation.
  class Agent < Resources::Agent
    ENDS = %w[wardrik.run.completed wardrik.run.failed wardrik.run.cancelled].freeze

    # Sends a message, and yields the events of the run that answers it until the run ends.
    #
    #   agent.stream("What's on fire?") do |event|
    #     print event.data.delta if event.type == "wardrik.message.delta"
    #   end
    #
    # When each interrupt is approved or denied, the interrupted run continues on the same stream.
    #
    # @param content [String] the message
    # @param id [String, nil] the message's ID. A retry with the same ID is queued once. Defaults to a random UUID.
    # @yieldparam event [Wardrik::Record]
    # @return [Enumerator, nil] an Enumerator of the events when no block is given
    def stream(content, id: nil, &block)
      return enum_for(:stream, content, id: id) unless block

      id ||= SecureRandom.uuid
      cursor = ask(content: content, id: id).cursor
      follow_run(id, cursor, &block)
    end

    # Sends a message, and returns when the run that answers it ends or waits for a person.
    #
    # @param content [String] the message
    # @param id [String, nil] the message's ID. Defaults to a random UUID.
    # @return [Wardrik::Reply]
    def reply(content, id: nil)
      id ||= SecureRandom.uuid
      text = nil
      stream(content, id: id) do |event|
        text = read_text(event) if event.type == "wardrik.message.completed"
        reply = build_reply(event, id, text)
        return reply if reply
      end
      raise APIConnectionError.new("The stream ended before the run did.", type: "connection")
    end

    private

    def follow_run(id, cursor)
      run = nil
      events = @runner.stream("agent.events", {agent: agent, conversation: conversation, after: cursor})
      events.each do |event|
        run = event.dig(:data, :run, :id) if starts_run?(event, id)
        next unless followed?(event, id, run)

        yield event
        break if ENDS.include?(event.type) && run_of(event) == run
      end
    end

    def followed?(event, id, run) = starts_run?(event, id) || asked?(event, id) || (!run.nil? && in_run?(event, run))

    def asked?(event, id) = event.type == "wardrik.message.created" && event.dig(:data, :message, :id) == id

    def starts_run?(event, id)
      event.type == "wardrik.run.started" && Array(event.dig(:data, :run, :message_ids)).include?(id)
    end

    def in_run?(event, run) = run_of(event) == run || event.type == "wardrik.agent.started"

    def run_of(event) = event["traceparent"].to_s.split("-")[1]

    def read_text(event)
      parts = event.dig(:data, :message, :parts) || []
      parts.select { |part| part.type == "text" }.map { |part| part.content.to_s }.join
    end

    def build_reply(event, id, text)
      fields = {message: id, run: run_of(event), text: nil, interrupts: [], error: nil}
      case event.type
      when "wardrik.run.interrupted" then Reply.new(**fields, status: "waiting", interrupts: event.dig(:data, :interrupts) || [])
      when "wardrik.run.completed" then Reply.new(**fields, status: "completed", text: text)
      when "wardrik.run.failed" then Reply.new(**fields, status: "failed", error: event.dig(:data, :error, :message))
      when "wardrik.run.cancelled" then Reply.new(**fields, status: "cancelled")
      end
    end
  end
end
