# frozen_string_literal: true

require "test_helper"
require "minitest/mock"
require "puma"
require "puma/events"
require "puma/plugin/wardrik"
require "wardrik/cli"

class PumaPluginTest < Minitest::Test
  Launcher = Struct.new(:events, :log_writer)

  class LogWriter
    attr_reader :lines

    def initialize = @lines = []

    def log(line) = @lines << line
  end

  def test_starts_the_worker_after_puma_boots_and_stops_it_with_puma
    reader, writer = IO.pipe
    worker = lambda do |_argv|
      writer.puts "started"
      sleep
    rescue SignalException
      writer.puts "stopped"
    end
    launcher = Launcher.new(Puma::Events.new, LogWriter.new)
    plugin = Puma::Plugins.find("wardrik").new

    Wardrik::CLI.stub(:start, worker) do
      plugin.start(launcher)
      launcher.events.fire_after_booted!
      assert_equal "started", Timeout.timeout(5) { reader.gets.chomp }

      launcher.events.fire_after_stopped!
      assert_equal "stopped", Timeout.timeout(5) { reader.gets.chomp }
    end
    assert_includes launcher.log_writer.lines, "Stopping the tool worker..."
    assert_raises(Errno::ECHILD) { Process.wait(plugin.worker_pid) }
  end
end
