# frozen_string_literal: true

# Writes lib/wardrik/operations.rb from wardrik_protocol's priv/v1 and wardrik_daemon's
# priv/openapi.json: the table of every operation the documents define, and a resource class with a
# method for each. A path item with no operationId is the conversation route of the operation its
# x-wardrik-operation names. With --check, fails instead if the file isn't what the documents make.
#
# The rules match sdk/typescript/scripts/generate.ts, so every SDK reads the documents the same way.

require "json"

ROOT = File.expand_path("../../..", __dir__)
PROTOCOL = ENV.fetch("WARDRIK_PROTOCOL", File.join(ROOT, "packages/wardrik_protocol/priv/v1"))
DAEMON = ENV.fetch("WARDRIK_DAEMON", File.join(ROOT, "packages/wardrik_daemon/priv/openapi.json"))
URN = "urn:wardrik:schema:v1:"
DAEMON_REF = "#/components/schemas/"

# Operations a token calls. Hooks and channels are answered for the services that post to them.
SKIPPED_SUBJECTS = %w[hook channel].freeze

# Streamed operations whose stream isn't a log of events, which this SDK doesn't follow yet.
UNFOLLOWED = %w[agent.timeline workflow_runs.get].freeze

def read_protocol(name) = JSON.parse(File.read(File.join(PROTOCOL, "#{name}.json")))

OPENAPI = read_protocol("openapi")
DAEMON_DOC = JSON.parse(File.read(DAEMON))

def find_schema(ref)
  return DAEMON_DOC.dig("components", "schemas", ref.delete_prefix(DAEMON_REF)) if ref.start_with?(DAEMON_REF)

  read_protocol(ref.delete_prefix(URN))
end

def find_param(node, document)
  return node unless node["$ref"]

  document.dig("components", "parameters", node["$ref"].delete_prefix("#/components/parameters/"))
end

def find_success(operation)
  operation["responses"].find { |code, _| code.start_with?("2") }.last
end

def find_properties(response)
  ref = response.dig("content", "application/json", "schema", "$ref")
  ref ? find_schema(ref)["properties"] || {} : {}
end

# An answer of one property is that property: `{interrupts: [...]}` is the list.
def find_unwrap(properties)
  (properties.length == 1) ? properties.keys.first : nil
end

# A list that pages answers its items and `next`, the cursor of the next page or null after the last.
def find_page(properties)
  return nil unless properties.length == 2 && Array(properties.dig("next", "type")).include?("null")

  properties.find { |_, schema| schema["type"] == "array" }&.first
end

def read_operations
  operations = []
  routes = {}

  [OPENAPI, DAEMON_DOC].each do |document|
    document["paths"].each do |path, methods|
      methods.each do |method, operation|
        next if SKIPPED_SUBJECTS.include?(operation["x-wardrik-subject"])

        unless operation["operationId"]
          routes[operation["x-wardrik-operation"]] = {method: method.upcase, path: path}
          next
        end

        params = (operation["parameters"] || []).map { |node| find_param(node, document) }
        success = find_success(operation)
        properties = find_properties(success)
        operations << {
          id: operation["operationId"],
          daemon: document.equal?(DAEMON_DOC),
          method: method.upcase,
          path: path,
          conversation: nil,
          summary: operation["summary"],
          description: operation["description"],
          path_params: path.scan(/\{([a-z_]+)\}/).flatten,
          query: params.select { |param| param["in"] == "query" }.map { |param| param["name"] },
          body: operation.key?("requestBody"),
          unwrap: find_unwrap(properties),
          page: find_page(properties),
          stream: (success["content"] || {}).key?("text/event-stream"),
          lines: (success["content"] || {}).key?("application/x-ndjson")
        }
      end
    end
  end

  routes.each do |id, route|
    operation = operations.find { |candidate| candidate[:id] == id }
    raise "#{route[:path]} is the conversation route of #{id}, which no operation is" unless operation
    raise "#{route[:path]} takes #{route[:method]}, and #{id} #{operation[:method]}" unless operation[:method] == route[:method]

    operation[:conversation] = route[:path]
  end

  operations
end

def pascal(text) = text.split(/[._]/).map(&:capitalize).join

def write_comment(lines, indent)
  lines.map { |line| line.empty? ? "#{indent}#" : "#{indent}# #{line}" }.join("\n")
end

SERVED = "Served by the Wardrik daemon and Wardrik Cloud, not by an app that embeds Wardrik."

def write_doc(operation, indent, positional, note = nil)
  lines = ["#{operation[:summary]}."]
  lines += ["", *operation[:description].split("\n")] if operation[:description]
  lines += ["", note] if note
  lines += ["", SERVED] if operation[:daemon]
  lines += ["", *positional.map { |name| "@param #{name} [String]" }, "@param input [Hash] the operation's other fields"]
  lines << "@return [Wardrik::Page]" if operation[:page]
  lines << "@return [Enumerator<Wardrik::Record>] each line of the answer, read as it arrives" if operation[:lines]
  write_comment(lines, indent)
end

def write_entry(operation)
  entry = {
    method: operation[:method],
    path: operation[:path],
    conversation: operation[:conversation],
    path_params: operation[:path_params],
    query: operation[:query],
    body: operation[:body],
    unwrap: operation[:unwrap],
    page: operation[:page],
    stream: operation[:stream],
    lines: operation[:lines]
  }
  fields = entry.map { |key, value| "#{key}: #{value.inspect}" }.join(", ")
  "    #{operation[:id].inspect} => {#{fields}}.freeze"
end

# A method of a resource: the path parameters the resource doesn't bind, by position, then the
# rest of the input as keywords. An agent's operations that may act on a conversation act on the
# one the agent is bound to.
def write_method(operation, prefix, bound)
  verb = operation[:id].delete_prefix("#{prefix}.")
  positional = operation[:path_params] - bound
  args = [*positional, "**input"].join(", ")
  given = [*bound.select { |name| operation[:path_params].include?(name) }.map { |name| "#{name}: @#{name}" },
    *((operation[:conversation] && bound.include?("agent")) ? ["conversation: @conversation"] : []),
    *positional.map { |name| "#{name}: #{name}" }]
  merged = given.empty? ? "input" : "input.merge(#{given.join(", ")})"
  note = (bound.include?("agent") && !operation[:conversation]) ? "Acts on the agent, never a conversation." : nil

  called = "#{write_doc(operation, "      ", positional, note)}\n      def #{verb}(#{args})\n        @runner.call(#{operation[:id].inspect}, #{merged})\n      end\n"
  return called unless operation[:stream] && !UNFOLLOWED.include?(operation[:id])

  streamed = write_comment(["Like `#{verb}`, then follows each new event as it's written. Starts after `after:`,",
    "or at the end of the log. Reconnects after a drop.", "",
    *positional.map { |name| "@param #{name} [String]" }, "@return [Wardrik::EventStream]"], "      ")
  "#{called}\n#{streamed}\n      def stream_#{verb}(#{args})\n        @runner.stream(#{operation[:id].inspect}, #{merged})\n      end\n"
end

def write_resource(operations, prefix)
  bound = (prefix == "agent") ? ["agent"] : []
  methods = operations
    .select { |operation| operation[:id].start_with?("#{prefix}.") }
    .map { |operation| write_method(operation, prefix, bound) }
    .join("\n")

  head =
    if prefix == "agent"
      <<~RUBY.gsub(/^(?=.)/, "    ").rstrip
        # The `agent.*` operations, bound to one agent and, where an operation takes one, one
        # conversation. Wardrik::Agent adds #stream and #reply.
        class Agent
          # @return [String] the agent's ID
          attr_reader :agent

          # @return [String, nil] the conversation the methods act on, or nil for the agent's own history
          attr_reader :conversation

          # @api private
          def initialize(runner, agent, conversation = nil)
            @runner = runner
            @agent = agent
            @conversation = conversation
          end
      RUBY
    else
      <<~RUBY.gsub(/^(?=.)/, "    ").rstrip
        # The `#{prefix}.*` operations. Reach them as `client.#{prefix}`.
        class #{pascal(prefix)}
          # @api private
          def initialize(runner)
            @runner = runner
          end
      RUBY
    end

  "#{head}\n\n#{methods}    end\n"
end

BANNER = <<~TEXT
  # frozen_string_literal: true

  # Generated by script/generate.rb from wardrik_protocol's priv/v1 and wardrik_daemon's
  # priv/openapi.json. Do not edit. Run `rake generate` after either changes.
TEXT

def write_operations(operations)
  prefixes = operations.map { |operation| operation[:id].split(".").first }.uniq
  grouped = prefixes - ["agent"]
  readers = grouped.map do |prefix|
    "      # @return [Wardrik::Resources::#{pascal(prefix)}] the `#{prefix}.*` operations\n" \
      "      def #{prefix}\n        @#{prefix} ||= Resources::#{pascal(prefix)}.new(runner)\n      end\n"
  end

  <<~RUBY
    #{BANNER}
    module Wardrik
      # Where each operation is served, and how its input travels.
      OPERATIONS = {
    #{operations.map { |operation| write_entry(operation) }.join(",\n")}
      }.freeze

      # One class for each group of operations.
      module Resources
    #{write_resource(operations, "agent")}
    #{grouped.map { |prefix| write_resource(operations, prefix) }.join("\n")}
        # A reader for each resource. Wardrik::Client includes it and supplies `runner`.
        module Catalog
    #{readers.join("\n")}    end
      end
    end
  RUBY
end

output = write_operations(read_operations)
target = File.expand_path("../lib/wardrik/operations.rb", __dir__)

if ARGV.include?("--check")
  unless File.exist?(target) && File.read(target) == output
    warn "#{target} is out of date; run `rake generate`."
    exit 1
  end
else
  File.write(target, output)
end
