# frozen_string_literal: true

module Wardrik
  # Reads server-sent events from chunks of a response body, in order.
  #
  # @api private
  class SSE
    # One server-sent event: its `id`, if it had one, and its `data`.
    Message = Data.define(:id, :data)

    def initialize
      @buffer = +""
      @data = []
      @id = nil
    end

    # Adds a chunk of the body, and yields each Message that it completes.
    def feed(chunk)
      @buffer << chunk
      while (line_end = @buffer.index(/\r\n|\r|\n/))
        line = @buffer.slice!(0, line_end)
        @buffer.slice!(0, @buffer.start_with?("\r\n") ? 2 : 1)
        message = read_line(line)
        yield message if message
      end
    end

    private

    def read_line(line)
      return finish_message if line.empty?
      return nil if line.start_with?(":")

      field, value = line.split(":", 2)
      value = value.to_s.delete_prefix(" ")
      @data << value if field == "data"
      @id = value if field == "id"
      nil
    end

    def finish_message
      message = @data.empty? ? nil : Message.new(id: @id, data: @data.join("\n"))
      @data = []
      @id = nil
      message
    end
  end
end
