# frozen_string_literal: true

require "securerandom"
require_relative "wardrik/version"
require_relative "wardrik/errors"
require_relative "wardrik/record"
require_relative "wardrik/sse"
require_relative "wardrik/http"
require_relative "wardrik/runner"
require_relative "wardrik/page"
require_relative "wardrik/event_stream"
require_relative "wardrik/operations"
require_relative "wardrik/resources/agents"
require_relative "wardrik/run_stream"
require_relative "wardrik/agent"
require_relative "wardrik/client"
require_relative "wardrik/webhook"
require_relative "wardrik/web_socket"
require_relative "wardrik/configuration"
require_relative "wardrik/tool_call"
require_relative "wardrik/outcome"
require_relative "wardrik/callbacks"
require_relative "wardrik/tool"
require_relative "wardrik/policy"
require_relative "wardrik/block_tool"
require_relative "wardrik/tool_offer"
require_relative "wardrik/worker"
require_relative "wardrik/handler"
require_relative "wardrik/railtie" if defined?(Rails::Railtie)

# The Ruby client for Wardrik, the open-source server for running agents. Start with Wardrik::Client.
module Wardrik
end
