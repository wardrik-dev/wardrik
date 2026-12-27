# frozen_string_literal: true

require "rails/generators"

module Wardrik
  module Generators
    # `bin/rails generate wardrik:tool LookupOrder` adds `app/tools/lookup_order_tool.rb`.
    class ToolGenerator < Rails::Generators::NamedBase
      source_root File.expand_path("templates", __dir__)
      namespace "wardrik:tool"
      desc "Adds a tool class to app/tools."

      def create_tool_file
        template "tool.rb", File.join("app/tools", class_path, "#{tool_class_name.demodulize.underscore}.rb")
      end

      private

      def tool_class_name = class_name.end_with?("Tool") ? class_name : "#{class_name}Tool"
    end
  end
end
