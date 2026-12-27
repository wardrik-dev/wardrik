# frozen_string_literal: true

require "test_helper"
require "wardrik/testing"

class Weather < Wardrik::Tool
  description "Get current weather"

  def execute(latitude:, longitude:)
    url = "https://api.open-meteo.com/v1/forecast?latitude=#{latitude}&longitude=#{longitude}&current=temperature_2m,wind_speed_10m"
    JSON.parse(Faraday.get(url).body)
  end
end

class Distance < Wardrik::Tool
  description "Calculates distance between two cities"
  parameter :origin, description: "Origin city name"
  parameter :destination, description: "Destination city name"
  parameter :units, type: :string, description: "metric or imperial", required: false

  def execute(origin:, destination:, units: "metric")
    "#{origin} to #{destination} in #{units}"
  end
end

class LookupOrderTool < Wardrik::Tool
  description "Finds an order by its number"

  def execute(number:, tool_call: nil)
    {number: number, agent: context.agent, call: tool_call&.id}
  end
end

class Triage < Wardrik::Tool
  description "Files a ticket"
  rescue_from ArgumentError do |error|
    {error: "Bad category: #{error.message}"}
  end

  def execute(category:)
    raise ArgumentError, category if category == "nonsense"

    halt "Filed as #{category}"
    "never"
  end
end

class Scheduler < Wardrik::Tool
  description "Books a meeting"
  parameters type: "object", properties: {start: {type: "string"}}, required: ["start"]

  def execute(**arguments) = arguments
end

class ToolTest < Minitest::Test
  def offer(tool) = Wardrik::ToolOffer.new(tool).describe

  def answer(tool, arguments)
    Wardrik::ToolOffer.new(tool).call(arguments, Wardrik::ToolCall.new(id: "call_1", name: "t", agent: "agt_1", run: "run_1"))
  end

  def test_offers_a_ruby_llm_readme_tool_unchanged
    assert_equal(
      {
        "name" => "weather",
        "description" => "Get current weather",
        "inputSchema" => {"type" => "object",
                          "properties" => {"latitude" => {"type" => "string"}, "longitude" => {"type" => "string"}},
                          "required" => %w[latitude longitude], "additionalProperties" => false},
        "annotations" => {"readOnlyHint" => false, "idempotentHint" => false, "openWorldHint" => false}
      },
      offer(Weather)
    )
  end

  def test_declared_parameters_give_types_descriptions_and_optional_arguments
    schema = offer(Distance)["inputSchema"]

    assert_equal({"type" => "string", "description" => "metric or imperial"}, schema["properties"]["units"])
    assert_equal %w[origin destination], schema["required"]
    assert_equal "Paris to Rome in metric", answer(Distance, {"origin" => "Paris", "destination" => "Rome"})["content"][0]["text"]
  end

  def test_names_a_tool_from_its_class_without_a_tool_suffix
    assert_equal "lookup_order", LookupOrderTool.tool_name
    assert_equal "tool_test--weather", Class.new(Weather) { def self.name = "ToolTest::Weather" }.tool_name
    assert_equal "orders", Class.new(Weather) { def self.tool_name = "orders" }.tool_name
  end

  def test_passes_the_call_as_context_and_as_the_tool_call_keyword
    result = answer(LookupOrderTool, {"number" => "R1"})

    assert_equal({"number" => "R1", "agent" => "agt_1", "call" => "call_1"}, result["structuredContent"])
    assert_nil LookupOrderTool.new.context
    assert_equal "agt_2", LookupOrderTool.new.call(tool_call: Wardrik::ToolCall.new(agent: "agt_2"), number: "R2")[:agent]
  end

  def test_halts_with_a_result_and_rescues_with_a_handler
    assert_equal "Filed as bug", answer(Triage, {"category" => "bug"})["content"][0]["text"]
    assert_equal({"error" => "Bad category: nonsense"}, answer(Triage, {"category" => "nonsense"})["structuredContent"])
  end

  def test_fails_a_call_whose_arguments_do_not_fit
    result = answer(Distance, {"origin" => "Paris"})

    assert result["isError"]
    assert_equal "Invalid tool arguments: missing keyword: destination", result["content"][0]["text"]
  end

  def test_call_runs_a_tool_directly_as_ruby_llm_does
    assert_equal "Paris to Rome in imperial", Distance.new.call(origin: "Paris", destination: "Rome", units: "imperial")
    assert_equal({error: "Invalid tool arguments: unknown keyword: planet"}, Distance.new.call(origin: "a", destination: "b", planet: "Mars"))
  end

  def test_takes_a_json_schema_for_its_parameters
    assert_equal({"type" => "object", "properties" => {"start" => {"type" => "string"}}, "required" => ["start"]}, offer(Scheduler)["inputSchema"])
  end

  def test_each_wardrik_setting_changes_what_the_worker_offers
    settings = {
      title: [-> { title "Order lookup" }, {"title" => "Order lookup"}],
      read_only: [-> { read_only }, {"annotations" => {"readOnlyHint" => true, "idempotentHint" => false, "openWorldHint" => false}}],
      idempotent: [-> { idempotent }, {"annotations" => {"readOnlyHint" => false, "idempotentHint" => true, "openWorldHint" => false}}],
      open_world: [-> { open_world }, {"annotations" => {"readOnlyHint" => false, "idempotentHint" => false, "openWorldHint" => true}}],
      timeout: [-> { timeout 10 }, {"_meta" => {"timeoutMs" => 10_000}}],
      max_result_bytes: [-> { max_result_bytes 16_384 }, {"_meta" => {"maxResultBytes" => 16_384}}],
      inline_limit: [-> { inline_limit 2_000 }, {"_meta" => {"maxResultBytes" => 2_000}}],
      namespace: [-> { namespace "crm" }, {"name" => "crm_lookup_order"}]
    }

    settings.each do |setting, (declare, offered)|
      tool = Class.new(LookupOrderTool) { def self.name = "LookupOrderTool" }
      tool.class_exec(&declare)
      assert_equal offered, offer(tool).slice(*offered.keys), "#{setting} changes what is offered"
    end
  end

  def test_labels_the_result_a_call_labels_and_says_so_in_the_outcome
    tool = Class.new(Wardrik::Tool) do
      def self.name = "ReadEmailTool"
      description "Reads an email"
      read_only

      def execute(sender:)
        label "outside" if sender == "customer"
        label "outside"
        "An email."
      end
    end
    bare = Class.new(Wardrik::Tool) do
      def self.name = "ReadNoteTool"
      description "Reads a note"

      def execute = "A note."
    end
    extend Wardrik::Testing

    assert_equal ["outside"], call_tool(tool, sender: "customer").labels
    assert_equal [], call_tool(bare).labels

    tool_call = Wardrik::ToolCall.new(id: "call_1", name: "read_email")
    result = tool.new.answer({"sender" => "customer"}, tool_call)
    assert_equal({"labels" => ["outside"]}, result["_meta"])
    refute bare.new.answer({}, Wardrik::ToolCall.new(id: "call_2")).key?("_meta")
  end

  def test_timeout_takes_anything_that_converts_to_seconds
    duration = Struct.new(:to_f).new(120.0)
    tool = Class.new(LookupOrderTool) { def self.name = "LookupOrderTool" }
    tool.timeout(duration)

    assert_equal({"timeoutMs" => 120_000}, offer(tool)["_meta"])
    assert_raises(ArgumentError) { tool.timeout(-1) }
    assert_raises(ArgumentError) { tool.max_result_bytes(0) }
  end

  def test_a_subclass_inherits_settings_without_changing_its_parent
    child = Class.new(Distance) do
      def self.name = "Child"
      read_only
      parameter :via, required: false
    end

    assert child.read_only?
    refute Distance.read_only?
    assert_equal %w[origin destination units], Distance.new.parameters_schema["properties"].keys
    assert_includes child.new.parameters_schema["properties"].keys, "via"
  end

  def test_runs_an_exclusive_tool_one_call_at_a_time
    running = Queue.new
    tool = Class.new(Wardrik::Tool) do
      def self.name = "Slow"
      description "Slow"
      exclusive
      define_method(:execute) do
        running << :start
        sleep 0.05
        running << :end
        "ok"
      end
    end

    2.times.map { Thread.new { answer(tool, {}) } }.each(&:join)

    assert_equal %i[start end start end], 4.times.map { running.pop }
  end

  def test_finds_named_tools_that_define_execute
    abstract = Class.new(Wardrik::Tool) { def self.name = "AbstractTool" }

    assert_includes Wardrik::Tool.offerable, Weather
    refute_includes Wardrik::Tool.offerable, abstract
  end

  class PartlyDeclaredTool < Wardrik::Tool
    description "Refund part of an order."
    parameter :amount, type: :integer, description: "Cents to refund"
    parameter :note, required: false
    parameter :reason, required: false

    def execute(order_id:, amount:, reason:, note: nil) = {order_id:, amount:, reason:, note:}
  end

  def test_declared_parameters_refine_the_keywords_of_execute
    schema = PartlyDeclaredTool.new.describe["inputSchema"]

    assert_equal %w[order_id amount reason note], schema["properties"].keys
    assert_equal({"type" => "string"}, schema["properties"]["order_id"])
    assert_equal({"type" => "integer", "description" => "Cents to refund"}, schema["properties"]["amount"])
    assert_equal %w[order_id amount reason], schema["required"]
  end

  def test_offers_only_the_class_that_a_name_names_after_a_reload
    stale = Class.new(Wardrik::Tool) { def execute = "old" }
    Object.const_set(:ReloadedTool, stale)
    Object.send(:remove_const, :ReloadedTool)
    fresh = Class.new(Wardrik::Tool) { def execute = "new" }
    Object.const_set(:ReloadedTool, fresh)

    assert_includes Wardrik::Tool.offerable, fresh
    refute_includes Wardrik::Tool.offerable, stale
  ensure
    Object.send(:remove_const, :ReloadedTool)
  end

  def test_ask_raises_because_a_tool_cannot_ask_while_it_runs
    assert_raises(Wardrik::InputRequiredError) { Weather.new.ask("Window or aisle?") }
  end

  def test_an_array_parameter_takes_the_type_of_its_items
    tool = Class.new(Wardrik::Tool) do
      def self.name = "Batch"
      description "Ships orders"
      parameter :ids, type: :array, of: :int, description: "The orders' IDs"
      parameter :notes, type: :array, required: false

      def execute(ids:, notes: []) = ids
    end

    properties = offer(tool)["inputSchema"]["properties"]

    assert_equal({"type" => "array", "description" => "The orders' IDs", "items" => {"type" => "integer"}}, properties["ids"])
    assert_equal({"type" => "array", "items" => {"type" => "string"}}, properties["notes"])
  end

  def test_of_on_a_type_that_is_not_an_array_says_what_to_fix
    error = assert_raises(ArgumentError) { Wardrik::Parameter.new(:id, type: :integer, of: :string) }

    assert_equal "The parameter id has type integer, so it can't take of:. Give it type: :array, or remove of:.", error.message
  end
end
