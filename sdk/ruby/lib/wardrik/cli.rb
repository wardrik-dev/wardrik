# frozen_string_literal: true

require "optparse"
require "wardrik"

module Wardrik
  # Runs the tool worker in the foreground, as `bin/tools` does in a Rails app. It offers every tool
  # class, answers calls until it gets SIGTERM or SIGINT, then waits for the calls that are running
  # before it stops.
  #
  #   Wardrik::CLI.start(ARGV)
  class CLI
    SIGNALS = %w[TERM INT].freeze

    # @param argv [Array<String>]
    # @return [void]
    def self.start(argv = ARGV)
      new(argv).run
    end

    # @param argv [Array<String>]
    def initialize(argv)
      @requires = []
      OptionParser.new do |options|
        options.banner = "Usage: bin/tools [options]"
        options.on("-r", "--require FILE", "Load FILE, which defines tools, before starting") { |file| @requires << file }
      end.parse!(argv)
    end

    # @return [void]
    # @raise [Wardrik::Error] when there are no tools to offer
    def run
      @requires.each { |file| require File.expand_path(file) }
      Railtie.log_to_stdout if defined?(Railtie)
      tools = Wardrik.config.tools
      raise Error, "There are no tools to offer. Add Wardrik::Tool classes to app/tools, or set config.tools." if tools.empty?

      client = Wardrik.client.with_tools(*tools)
      serve(client)
    end

    private

    def serve(client)
      reader, writer = IO.pipe
      previous = SIGNALS.to_h { |signal| [signal, trap(signal) { writer.write_nonblock(".", exception: false) }] }
      worker = Thread.new { client.work }
      worker.report_on_exception = false
      Thread.pass until IO.select([reader], nil, nil, 0.5) || !worker.alive?
      client.stop(timeout: Wardrik.config.shutdown_timeout)
      worker.join
    ensure
      previous&.each { |signal, handler| trap(signal, handler || "DEFAULT") }
      reader&.close
      writer&.close
    end
  end
end
