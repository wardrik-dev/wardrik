# frozen_string_literal: true

require "json"

module Wardrik
  # An Enumerable of the events after a cursor. The `stream_*` methods return one.
  #
  #   events = client.agent("support").stream_events(after: saved_cursor)
  #   events.each { |event| save(event, events.cursor) }
  #
  # - Each event is a Wardrik::Record, such as `event.type` and `event.data`.
  # - Reconnects after a drop, and resumes after `cursor`.
  # - Raises a Wardrik::APIStatusError for a status below 500.
  # - Deltas and tool progress don't move the cursor, and aren't sent again after a reconnect.
  # - A `wardrik.events.dropped` event means that events after the cursor were trimmed from the log.
  # - Never ends by itself. Leave it with `break`.
  class EventStream
    include Enumerable

    FIRST_DELAY = 0.25
    LAST_DELAY = 10.0

    # @return [String, nil] the cursor to resume after. Save it and pass it back as `after:`.
    attr_reader :cursor

    # @api private
    def initialize(http, path, query:, after:, head:)
      @http = http
      @path = path
      @query = query
      @cursor = after
      @head = head
    end

    # Yields each event as the server sends it, until you `break`.
    # @yieldparam event [Wardrik::Record]
    def each
      return enum_for(:each) unless block_given?

      @cursor ||= @head.call
      delay = FIRST_DELAY
      loop do
        @http.stream_messages(@path, query: @query, last_event_id: @cursor) do |message|
          delay = FIRST_DELAY
          event = Record.new(JSON.parse(message.data))
          @cursor = message.id if message.id
          yield event
        end
      rescue APIConnectionError
        delay = wait(delay)
      rescue APIStatusError => e
        raise if e.status < 500

        delay = wait(delay)
      end
    end

    private

    def wait(delay)
      sleep(delay)
      [delay * 2, LAST_DELAY].min
    end
  end
end
