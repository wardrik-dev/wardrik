# frozen_string_literal: true

require "rails/generators"

module Wardrik
  module Generators
    # `bin/rails generate wardrik:tool LookupOrder` adds `app/tools/lookup_order_tool.rb`, and
    # `spec/tools/lookup_order_tool_spec.rb` or `test/tools/lookup_order_tool_test.rb`.
    class ToolGenerator < Rails::Generators::NamedBase
      source_root File.expand_path("templates", __dir__)
      namespace "wardrik:tool"
      desc "Adds a tool class to app/tools."

      def create_tool_file
        template "tool.rb", File.join("app/tools", class_path, "#{file_name_with_suffix}.rb")
      end

      # Writes a spec when the app has the `spec/` directory that rspec-rails sets up, and a test
      # otherwise.
      def create_test_file
        if File.directory?(File.join(destination_root, "spec"))
          template "tool_spec.rb", File.join("spec/tools", class_path, "#{file_name_with_suffix}_spec.rb")
        else
          template "tool_test.rb", File.join("test/tools", class_path, "#{file_name_with_suffix}_test.rb")
        end
      end

      private

      def tool_class_name = class_name.end_with?("Tool") ? class_name : "#{class_name}Tool"

      def file_name_with_suffix = tool_class_name.demodulize.underscore
    end
  end
end
