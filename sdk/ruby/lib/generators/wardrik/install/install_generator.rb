# frozen_string_literal: true

require "rails/generators"

module Wardrik
  module Generators
    # `bin/rails generate wardrik:install` adds an initializer, `ApplicationTool` and `bin/tools`.
    class InstallGenerator < Rails::Generators::Base
      source_root File.expand_path("templates", __dir__)
      namespace "wardrik:install"
      desc "Adds config/initializers/wardrik.rb, app/tools/application_tool.rb and bin/tools."

      def copy_files
        template "config/initializers/wardrik.rb"
        template "app/tools/application_tool.rb"
        template "bin/tools"
        chmod "bin/tools", 0o755 & ~File.umask, verbose: false
      end
    end
  end
end
