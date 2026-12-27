# frozen_string_literal: true

require "test_helper"

class RunnerTest < Minitest::Test
  include Helpers

  def test_leaves_out_the_conversation_of_an_agent_operation
    stub_request(:put, "#{URL}/v1/agents/support").with(body: {model: "m"}).to_return(json({}))

    client.agent("support", conversation: "C1").define(model: "m")
  end

  def test_refuses_a_conversation_for_an_operation_without_one
    error = assert_raises(ArgumentError) { client.run("agent.define", agent: "support", conversation: "C1") }

    assert_equal "agent.define acts on an agent, not a conversation", error.message
  end

  def test_refuses_an_empty_path_parameter
    assert_raises(ArgumentError) { client.agent("").read }
  end
end
