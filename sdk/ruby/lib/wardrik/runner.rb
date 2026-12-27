# frozen_string_literal: true

require "erb"

module Wardrik
  # Runs operations by their ID over HTTP: puts each input field in the path, the query or the body.
  #
  # @api private
  class Runner
    attr_reader :http

    def initialize(http)
      @http = http
    end

    # Runs operation `id` with `input`, and returns its answer as a Record, an answer of one
    # property as that property, and a list that pages as a Page.
    def call(id, input)
      entry = OPERATIONS.fetch(id)
      return read_lines(id, input) if entry[:lines]

      path, query, body = build_request(id, input)
      answer = @http.request_json(entry[:method], path, query: query, body: body)
      return Page.new(self, id, input, answer) if entry[:page]

      unwrapped = (entry[:unwrap] && answer) ? answer[entry[:unwrap]] : answer
      Record.wrap(unwrapped)
    end

    # Returns an EventStream of the streamed operation `id`.
    def stream(id, input)
      path, query, = build_request(id, input)
      after = query.delete("after")
      EventStream.new(@http, path, query: query, after: after, head: -> { read_head(id, input) })
    end

    # Returns an Enumerator of the lines of JSON that operation `id` answers, each a Record. It
    # sends the request each time it's iterated, and reads each line as it arrives.
    def read_lines(id, input)
      path, query, = build_request(id, input)
      Enumerator.new do |lines|
        @http.read_lines(path, query: query) { |line| lines << Record.wrap(line) }
      end
    end

    private

    # Where a log stands now, so a stream opened without a cursor holds one from the start.
    def read_head(id, input)
      fields = stringify(input)
      return call("agent.read", {"agent" => fields["agent"], "conversation" => fields["conversation"]})["cursor"] if id == "agent.events"

      call("events.head", {"agents" => fields["agents"]})
    end

    # The request operation `id` makes. Given a conversation, it goes to the operation's
    # conversation route, which an operation without one can't take.
    def build_request(id, input)
      entry = OPERATIONS.fetch(id)
      fields = stringify(input)
      on_conversation = !fields["conversation"].nil?
      raise ArgumentError, "#{id} acts on an agent, not a conversation" if on_conversation && entry[:conversation].nil?

      names = entry[:path_params] + (on_conversation ? ["conversation"] : [])
      template = on_conversation ? entry[:conversation] : entry[:path]
      path = names.reduce(template) { |built, name| built.sub("{#{name}}", encode_segment(name, fields[name])) }
      query = entry[:query].to_h { |name| [name, fields[name]] }.compact
      taken = entry[:path_params] + entry[:query] + ["conversation"]
      body = entry[:body] ? fields.except(*taken) : nil
      [path, query, body]
    end

    def stringify(input) = input.to_h { |key, value| [key.to_s, value] }.compact

    def encode_segment(name, value)
      raise ArgumentError, "#{name} is a non-empty string; got #{value.inspect}" unless value.is_a?(String) && !value.empty?

      ERB::Util.url_encode(value)
    end
  end
end
