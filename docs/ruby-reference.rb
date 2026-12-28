# frozen_string_literal: true

# Writes the Ruby SDK's reference from its YARD comments, into src/content/docs/sdk/ruby/.
#
#   BUNDLE_GEMFILE=../sdk/ruby/Gemfile bundle exec ruby ruby-reference.rb
#
# With --check, the script writes nothing, and fails if a public class, module or method has no
# description. The Ruby SDK's `rake check` runs it that way.

require "fileutils"
require "json"
require "yard"

DOCS = File.expand_path(__dir__)
SDK = File.expand_path("../sdk/ruby", DOCS)
OUT = File.join(DOCS, "src/content/docs/sdk/ruby")
URL = "/sdk/ruby"

GROUPS = {
  "Client" => %w[Wardrik::Client Wardrik::Agent Wardrik::RunStream Wardrik::Reply Wardrik::EventStream Wardrik::Page Wardrik::Record],
  "Tools and webhooks" => %w[Wardrik::Tool Wardrik::Callbacks Wardrik::Callbacks::ClassMethods Wardrik::ToolCall Wardrik::Parameter Wardrik::Configuration Wardrik::CLI Wardrik::Railtie Wardrik::Handler Wardrik::Webhook],
  "Testing tools" => %w[Wardrik::Testing Wardrik::Outcome Wardrik::TestHelper Wardrik::RSpec::Matchers Wardrik::RSpec::Matchers::OutcomeMatcher],
  "Operations" => :resources,
  "Errors" => :errors
}.freeze

Page = Struct.new(:group, :object) do
  def name = object.path.delete_prefix("Wardrik::").delete_prefix("Resources::")

  def slug = name.downcase.gsub("::", "-")

  def url = "#{URL}/classes/#{slug}/"

  def link = "[`#{name}`](#{url})"
end

def main(check:)
  YARD::Registry.clear
  YARD::Logger.instance.level = YARD::Logger::ERROR
  YARD.parse(Dir[File.join(SDK, "lib/**/*.rb")])
  pages = read_pages
  return check_pages(pages) if check

  FileUtils.rm_rf(OUT)
  write("readme", "Ruby SDK", File.read(File.join(SDK, "README.md")).sub(/\A# .*\n+/, ""))
  write("globals", "Ruby SDK reference", render_index(pages))
  links = pages.to_h { |page| [page.object.path, page.link] }
  pages.each { |page| write("classes/#{page.slug}", page.name, render_page(page, links)) }
  puts "Wrote #{pages.size + 2} pages to #{OUT.delete_prefix("#{DOCS}/")}"
end

def read_pages
  GROUPS.flat_map do |group, names|
    objects = case names
    when :resources then public_objects.select { |object| object.namespace.path == "Wardrik::Resources" && !%w[Wardrik::Resources::Catalog Wardrik::Resources::Agent].include?(object.path) }
    when :errors then public_objects.select { |object| object.type == :class && object.inheritance_tree.map(&:path).include?("Wardrik::Error") }
    else names.map { |name| YARD::Registry.at(name) || abort("#{name} isn't in the SDK.") }
    end
    objects.sort_by(&:path).uniq.map { |object| Page.new(group, object) }
  end
end

def public_objects
  YARD::Registry.all(:class, :module).reject { |object| private_api?(object) }
end

def private_api?(object)
  object.tag(:api)&.text == "private"
end

def check_pages(pages)
  objects = pages.map(&:object) + pages.flat_map { |page| public_methods(page.object) }
  missing = objects.select { |object| object.docstring.strip.empty? && object.tags(:return).empty? }
  missing.each { |object| warn "#{object.file}:#{object.line}: #{object.path} has no description." }
  exit(missing.empty? ? 0 : 1)
end

def public_methods(object)
  object.meths(inherited: true, included: false).select do |meth|
    next false unless meth.namespace.path.start_with?("Wardrik::")

    meth.visibility == :public && !private_api?(meth) && meth.name != :method_missing && meth.name != :respond_to_missing?
  end
end

def write(path, title, body)
  file = File.join(OUT, "#{path}.md")
  FileUtils.mkdir_p(File.dirname(file))
  head = "---\neditUrl: false\nnext: false\nprev: false\ntitle: #{JSON.generate(title)}\n---\n\n"
  File.write(file, "#{head}#{body.strip}\n")
end

def render_index(pages)
  intro = "Require `wardrik`, then make a `Wardrik::Client`. The operations are on the client, " \
    "such as `client.agents`. Methods take the IDs in the path by position, and everything else " \
    "as keywords.\n\n`Wardrik.new_conversation_id` returns an ID for a new conversation."
  lists = pages.group_by(&:group).map do |group, listed|
    "## #{group}\n\n" + listed.map { |page| "- #{page.link}" }.join("\n")
  end
  join(intro, *lists)
end

def render_page(page, links)
  object = page.object
  join(
    render_docstring(object.docstring),
    render_superclass(object, links),
    render_attributes(object, links),
    render_methods(object, links)
  )
end

def render_superclass(object, links)
  return "" unless object.type == :class

  parent = links[object.superclass.path]
  parent ? "Extends #{parent}." : ""
end

def render_attributes(object, links)
  attributes = object.attributes[:instance].filter_map do |name, pair|
    reader = pair[:read]
    next if reader.nil? || reader.visibility != :public || private_api?(reader)

    describe_value("`#{name}`", reader.tag(:return), links)
  end
  attributes.empty? ? "" : "## Attributes\n\n#{attributes.join("\n")}"
end

def render_methods(object, links)
  methods = public_methods(object).reject(&:is_attribute?)
  methods.sort_by! { |meth| [(meth.name == :initialize) ? 0 : 1, (meth.scope == :class) ? 0 : 1] }
  return "" if methods.empty?

  "## Methods\n\n" + methods.map { |meth| render_method(object, meth, links) }.join("\n\n")
end

def render_method(object, meth, links)
  name = method_title(object, meth)
  join(
    "### #{name}",
    "```ruby\n#{format_signature(name, meth)}\n```",
    render_docstring(meth.docstring),
    render_tags(meth, links)
  )
end

def method_title(object, meth)
  return "#{object.name}.new" if meth.name == :initialize
  return "#{object.name}.#{meth.name}" if meth.scope == :class

  meth.name.to_s
end

def format_signature(name, meth)
  arguments = meth.parameters.map { |param, default| default ? "#{param.delete_suffix(":")}: #{default}" : param }
  arguments = arguments.map { |argument| argument.sub(/: \z/, ":") }
  line = arguments.empty? ? name : "#{name}(#{arguments.join(", ")})"
  return line if line.size <= 96

  "#{name}(\n#{arguments.map { |argument| "  #{argument}" }.join(",\n")}\n)"
end

def render_tags(meth, links)
  params = meth.tags(:param).map { |tag| describe_value("`#{tag.name}`", tag, links) }
  returns = meth.tags(:return).map { |tag| describe_value("Returns", tag, links) }
  raises = meth.tags(:raise).map { |tag| describe_value("Raises", tag, links) }
  join(params.join("\n"), (returns + raises).join("\n"))
end

def describe_value(label, tag, links)
  return "- #{label}" if tag.nil?

  types = (tag.types || []).map { |type| link_type(type, links) }.join(" or ")
  text = tag.text.to_s.split.join(" ")
  line = "- #{label}"
  line += " (#{types})" unless types.empty?
  line += ": #{escape(text)}" unless text.empty?
  line
end

def link_type(type, links)
  path = type.sub(/\A::/, "")
  links[path] || links["Wardrik::#{path}"] || "`#{type}`"
end

def render_docstring(docstring)
  blocks = docstring.to_s.split(/\n{2,}/)
  blocks.map { |block| block.start_with?("  ") ? "```ruby\n#{dedent(block)}\n```" : escape(block) }.join("\n\n")
end

def dedent(block)
  indent = block.lines.reject { |line| line.strip.empty? }.map { |line| line[/\A */].size }.min
  block.lines.map { |line| line[indent..] || "\n" }.join.rstrip
end

def escape(text)
  text.split(/(`[^`]*`)/).map { |part| part.start_with?("`") ? part : part.gsub("<", "&lt;") }.join
    .gsub(/\{([A-Z][\w:#.]*)\}/) { "`#{Regexp.last_match(1)}`" }
end

def join(*parts)
  parts.reject { |part| part.to_s.strip.empty? }.join("\n\n")
end

main(check: ARGV.include?("--check"))
