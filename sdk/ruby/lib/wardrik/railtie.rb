# frozen_string_literal: true

module Wardrik
  # Sets the gem up in a Rails app. The deployment's URL and token come from `WARDRIK_URL` and
  # `WARDRIK_TOKEN`, or else from `wardrik.url` and `wardrik.token` in the app's credentials. The
  # worker is named for the app and logs to `Rails.logger`.
  #
  # Each call runs inside the app's reloader, as a job does, so it returns its database connections
  # and resets `ActiveSupport::CurrentAttributes` when it ends. An exception that a tool doesn't
  # rescue is reported to `Rails.error`, with the call's ToolCall#to_h as its context.
  #
  # Settings in `config.wardrik`, such as `config.wardrik.executor` or `config.wardrik.on_error`,
  # are copied to Wardrik.config.
  class Railtie < Rails::Railtie
    config.wardrik = ActiveSupport::OrderedOptions.new

    initializer "wardrik.configuration", before: :load_config_initializers do |app|
      credentials = app.credentials.wardrik || {}
      Wardrik.config.url ||= ENV.fetch("WARDRIK_URL") { credentials[:url] }
      Wardrik.config.token ||= ENV.fetch("WARDRIK_TOKEN") { credentials[:token] }
      Wardrik.config.name = app.class.module_parent_name.underscore.dasherize
      Wardrik.config.executor = app.reloader
      Wardrik.config.on_error = ->(error, context) { Rails.error.report(error, handled: false, context: context.to_h) }
    end

    initializer "wardrik.settings", after: :load_config_initializers do |app|
      app.config.wardrik.each { |setting, value| Wardrik.config.public_send(:"#{setting}=", value) }
    end

    initializer "wardrik.logger", after: :initialize_logger do
      Wardrik.config.logger = Rails.logger
    end

    # Copies the log to standard output in development, as `rails server` does, so that `bin/tools`
    # shows each call.
    #
    # @api private
    def self.log_to_stdout
      return unless Rails.env.development?
      return if ActiveSupport::Logger.logger_outputs_to?(Rails.logger, $stdout, $stderr)

      Rails.logger.broadcast_to(ActiveSupport::Logger.new($stdout))
    end

    # Loads the classes in `app/tools`, so that the worker finds them.
    #
    # @api private
    def self.load_tools
      path = Rails.root.join("app/tools")
      Rails.autoloaders.main.eager_load_dir(path) if path.directory?
    end
  end
end
