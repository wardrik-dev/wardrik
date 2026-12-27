# frozen_string_literal: true

require "puma/plugin"

# Runs the tool worker beside Puma, in a process of its own that Puma starts after it boots and
# stops when it stops. Add `plugin :wardrik` to `config/puma.rb`.
Puma::Plugin.create do
  attr_reader :launcher, :worker_pid

  def start(launcher)
    @launcher = launcher
    @puma_pid = $$
    in_background { watch_worker }
    events = launcher.events
    if Gem::Version.new(Puma::Const::VERSION) < Gem::Version.new("7")
      events.on_booted { start_worker }
      events.on_stopped { stop_worker }
      events.on_restart { stop_worker }
    else
      events.after_booted { start_worker }
      events.after_stopped { stop_worker }
      events.before_restart { stop_worker }
    end
  end

  private

  def start_worker
    @worker_pid = fork { run_worker }
  end

  def run_worker
    status = 1
    Process.setproctitle("tools worker of puma #{@puma_pid}")
    Thread.new { watch_puma }
    load_app
    require "wardrik/cli"
    Wardrik::CLI.start([])
    status = 0
  rescue => e
    log "The tool worker failed: #{e.message}"
  ensure
    exit!(status)
  end

  def load_app
    return if defined?(Rails.application) && Rails.application&.initialized?

    environment = File.expand_path("config/environment.rb")
    require environment if File.exist?(environment)
  end

  def stop_worker
    return unless worker_pid

    log "Stopping the tool worker..."
    Process.kill(:TERM, worker_pid)
    Process.wait(worker_pid)
  rescue Errno::ECHILD, Errno::ESRCH
    nil
  end

  def watch_puma
    sleep 2 until Process.ppid != @puma_pid
    Process.kill(:TERM, $$)
  end

  def watch_worker
    loop do
      sleep 2
      next unless worker_pid
      next unless Process.waitpid(worker_pid, Process::WNOHANG)

      log "The tool worker stopped, so Puma stops too."
      Process.kill(:INT, @puma_pid)
      break
    rescue Errno::ECHILD
      break
    end
  end

  def log(...)
    launcher.log_writer.log(...)
  rescue Errno::EIO, Errno::EPIPE, Errno::EBADF
    nil
  end
end
