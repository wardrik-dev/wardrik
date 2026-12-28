# frozen_string_literal: true

require "logger"

module Wardrik
  # The settings that Wardrik.configure sets.
  #
  #   Wardrik.configure do |config|
  #     config.name = "shop"
  #   end
  class Configuration
    # @return [String, nil] the deployment's URL, which can carry the token. Defaults to
    #   `ENV["WARDRIK_URL"]`, then to `wardrik.url` in a Rails app's credentials.
    attr_accessor :url

    # @return [String, nil] the token. Defaults to `ENV["WARDRIK_TOKEN"]`, then to `wardrik.token`
    #   in a Rails app's credentials.
    attr_accessor :token

    # @return [String] this app's name as a tool worker. In a Rails app, the app's name.
    attr_accessor :name

    # @return [Logger] where the worker logs. `Rails.logger` in a Rails app.
    attr_writer :logger

    # @return [Numeric] the seconds a stopping worker waits for the calls that are running
    attr_accessor :shutdown_timeout

    # @return [Array<Class>] the tool classes the worker offers
    attr_writer :tools

    # @return [Hash{String => Class}] the Wardrik::Policy classes the worker serves, by the pattern
    #   of the calls that each one decides, such as `{"crm/delete_*" => SubscriberDeletion}`
    attr_writer :policies

    # @return [#wrap, nil] what each call runs inside, such as a job or a request. In a Rails app,
    #   the app's reloader, so each call returns its database connections and resets
    #   `ActiveSupport::CurrentAttributes`.
    attr_accessor :executor

    # @return [#call, nil] what gets each exception that a call raises and that no
    #   Tool.rescue_from handler catches, with the exception and the Wardrik::ToolCall. In a Rails
    #   app, it reports to `Rails.error`.
    #
    #   config.on_error = ->(error, context) { warn "#{error.message} #{context.to_h}" }
    attr_accessor :on_error

    def initialize
      @name = "wardrik-ruby"
      @shutdown_timeout = 25
    end

    # @return [Logger]
    def logger
      @logger ||= Logger.new($stderr, progname: "wardrik")
    end

    # Runs the block inside #executor, if there is one.
    #
    # @api private
    def wrap(&)
      executor ? executor.wrap(&) : yield
    end

    # The tool classes the worker offers: those set with `tools=`, or else every Wardrik::Tool
    # subclass that is loaded. In a Rails app, the classes in `app/tools` are loaded first.
    #
    # @return [Array<Class>]
    def tools
      return @tools if @tools

      Railtie.load_tools if defined?(Railtie)
      Tool.offerable
    end

    # The Wardrik::Policy classes the worker serves, by pattern. None unless set.
    #
    # @return [Hash{String => Class}]
    def policies = @policies || {}

    # The tools and the bound policies that the worker offers.
    #
    # @api private
    # @return [Array<Class, Wardrik::Policy>]
    def offers = tools + Policy.bind(policies)
  end

  class << self
    # @return [Wardrik::Configuration]
    def config
      @config ||= Configuration.new
    end

    # Sets the gem's settings, in a Rails app's `config/initializers/wardrik.rb`.
    #
    # @yieldparam config [Wardrik::Configuration]
    # @return [void]
    def configure
      yield config
      @client = nil
      @handler = nil
    end

    # The client that Wardrik.configure describes, made once.
    #
    # @return [Wardrik::Client]
    def client
      @client ||= Client.new(url: config.url, token: config.token, name: config.name, default_tools: -> { config.offers })
    end

    # A Rack app for a Rails app's routes that answers calls to Wardrik.client's tools, with the
    # secret in `ENV["WARDRIK_WORKER_SECRET"]`. It makes the client's handler on its first request,
    # so the routes load without the token or the secret. Rails can then precompile assets without
    # a token or secret.
    #
    #   # config/routes.rb
    #   mount Wardrik.handler, at: "/wardrik/tools"
    #
    # @return [#call]
    def handler
      ->(env) { (@handler ||= client.handler).call(env) }
    end

    # @return [Logger]
    def logger = config.logger
  end
end
