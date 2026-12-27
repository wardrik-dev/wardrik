# frozen_string_literal: true

require_relative "lib/wardrik/version"

Gem::Specification.new do |spec|
  spec.name = "wardrik"
  spec.version = Wardrik::VERSION
  spec.summary = "The Ruby client for Wardrik, the open-source server for running agents."
  spec.description = "Talk to agents on a Wardrik server from Ruby and Rails: define agents, send messages, " \
    "follow their events, approve their calls, and act for the people of your app."
  spec.homepage = "https://docs.wardrik.tech"
  spec.license = "Apache-2.0"
  spec.authors = ["Wardrik"]
  spec.required_ruby_version = ">= 3.2"
  spec.metadata = {
    "source_code_uri" => "https://github.com/wardrik-dev/wardrik/tree/main/sdk/ruby",
    "changelog_uri" => "https://github.com/wardrik-dev/wardrik/blob/main/sdk/ruby/CHANGELOG.md",
    "rubygems_mfa_required" => "true"
  }
  spec.files = Dir["lib/**/*.rb", "lib/**/*.tt", "README.md", "CHANGELOG.md", "LICENSE"]
end
