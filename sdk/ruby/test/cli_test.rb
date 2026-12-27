# frozen_string_literal: true

require "test_helper"
require "wardrik/cli"

class Greeting < Wardrik::Tool
  description "Greets a person"

  def execute(name:) = "Hello, #{name}."
end

class CLITest < Minitest::Test
  class FakeClient
    attr_reader :tools, :stopped_with

    def initialize
      @stopped = Queue.new
      @working = Queue.new
    end

    def with_tools(*tools)
      @tools = tools.flatten
      self
    end

    def work
      @working << true
      @stopped.pop
    end

    def stop(timeout:)
      @stopped_with = timeout
      @stopped << true
    end

    def wait_until_working = Timeout.timeout(5) { @working.pop }
  end

  def setup
    @client = FakeClient.new
    Wardrik.config.tools = [Greeting]
    Wardrik.config.shutdown_timeout = 7
    Wardrik.instance_variable_set(:@client, @client)
  end

  def teardown
    Wardrik.config.tools = nil
    Wardrik.config.shutdown_timeout = 25
    Wardrik.instance_variable_set(:@client, nil)
  end

  %w[TERM INT].each do |signal|
    define_method(:"test_stops_cleanly_on_sig#{signal.downcase}") do
      running = Thread.new { Wardrik::CLI.start([]) }
      @client.wait_until_working
      Process.kill(signal, Process.pid)
      running.join(5)

      refute running.alive?
      assert_equal [Greeting], @client.tools
      assert_equal 7, @client.stopped_with
    end
  end

  def test_refuses_to_start_without_tools
    Wardrik.config.tools = []

    error = assert_raises(Wardrik::Error) { Wardrik::CLI.start([]) }
    assert_match "no tools to offer", error.message
  end
end
