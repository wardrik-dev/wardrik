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
  # - #stream, #follow and #reply also follow the run that answers a message.
  # - Methods that can act on a conversation act on #conversation.
  class Agent < Resources::Agent
    # Sends a message, and returns the stream of the run that answers it. The stream ends when the
    # run ends or waits for a person.
    #
    #   agent.stream("Write a haiku.").text.each { |delta| print delta }
    #
    #   agent.stream("Refund order 1042.") do |event|
    #     puts event.type
    #   end
    #
    # With a block, yields each event and then returns the stream, whose #reply says how the run ended.
    #
    # @param content [String] the message
    # @param id [String, nil] the message's ID. A retry with the same ID is queued once. Defaults to a random UUID.
    # @param metadata [Hash, nil] data for your app's own tools, which read it as `context.metadata`.
    #   The model doesn't read it.
    # @yieldparam event [Wardrik::Record]
    # @return [Wardrik::RunStream]
    def stream(content, id: nil, metadata: nil, &block)
      asked = ask(content: content, id: id || SecureRandom.uuid, **{metadata:}.compact)
      events = @runner.stream("agent.events", {agent: agent, conversation: conversation, after: asked.cursor})
      run_stream = RunStream.new(events, message: asked.id)
      run_stream.each(&block) if block
      run_stream
    end

    # Follows a run again from a cursor, and returns its stream. Use it to continue a run after a
    # person approves or denies its calls, or after a dropped connection.
    #
    #   stream = agent.follow(saved_run, after: saved_cursor)
    #
    # @param run [String] the run's ID, from RunStream#run or Reply#run
    # @param after [String] the cursor to resume after, from RunStream#cursor
    # @return [Wardrik::RunStream]
    def follow(run, after:)
      events = @runner.stream("agent.events", {agent: agent, conversation: conversation, after: after})
      RunStream.new(events, run: run)
    end

    # Sends a message, and returns when the run that answers it ends or waits for a person.
    #
    # @param content [String] the message
    # @param id [String, nil] the message's ID. Defaults to a random UUID.
    # @param metadata [Hash, nil] data for your app's own tools. See #stream.
    # @return [Wardrik::Reply]
    def reply(content, id: nil, metadata: nil)
      stream(content, id: id, metadata: metadata).reply
    end
  end
end
