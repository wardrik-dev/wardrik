# frozen_string_literal: true

require "test_helper"

class Forecast < Wardrik::Tool
  description "Forecasts the weather"

  def execute(city:) = "Sunny in #{city}"
end

class Tide < Wardrik::Tool
  description "Gives the next high tide"

  def execute(port:) = "06:12 at #{port}"
end

class WithToolsTest < Minitest::Test
  include Helpers

  Wrapped = Struct.new(:tool) do
    def to_tool = tool
  end

  def offered(client) = client.instance_variable_get(:@worker).tool_names.sort

  def test_takes_tools_one_by_one_in_an_array_or_splatted
    list = [Forecast, Tide]

    assert_equal %w[forecast tide], offered(client.with_tools(Forecast, Tide))
    assert_equal %w[forecast tide], offered(client.with_tools([Forecast, Tide]))
    assert_equal %w[forecast tide], offered(client.with_tools(*list))
  end

  def test_takes_an_instance_as_well_as_a_class
    assert_equal %w[forecast], offered(client.with_tools(Forecast.new))
  end

  def test_skips_nil_and_converts_an_object_that_answers_to_tool
    assert_equal %w[forecast tide], offered(client.with_tools(nil, Forecast, [nil, Wrapped.new(Tide)]))
  end

  def test_nil_alone_removes_every_tool
    tools = client.with_tools(Forecast, Tide)
    tools.tool("note", description: "Notes.") { "ok" }

    assert_empty offered(tools.with_tools(nil))
  end
end
