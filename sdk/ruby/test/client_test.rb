# frozen_string_literal: true

require "test_helper"

class ClientTest < Minitest::Test
  include Helpers

  def test_keeps_the_older_names_of_error_classes
    assert_same Wardrik::InvalidRequestError, Wardrik::BadRequestError
    assert_same Wardrik::UnauthorizedError, Wardrik::AuthenticationError
    assert_same Wardrik::ForbiddenError, Wardrik::PermissionDeniedError
  end

  def test_takes_the_token_from_the_url
    stub_request(:get, "#{URL}/v1/health").with(headers: {"authorization" => "Bearer wdk_secret"}).to_return(json({"checks" => []}))
    client = Wardrik::Client.new(url: "http://wdk_secret@wardrik.test", token: nil)

    assert_equal URL, client.url
    assert_equal [], client.health.check.checks
  end

  def test_takes_the_password_of_the_url_as_the_token
    assert_equal "https://agents.example.com", Wardrik::Client.new(url: "https://admin:pa%2Fss@agents.example.com").url
  end

  def test_reads_the_url_from_the_environment
    ENV["WARDRIK_URL"] = "http://wdk_env@wardrik.test"

    assert_equal URL, Wardrik::Client.new.url
  ensure
    ENV.delete("WARDRIK_URL")
  end

  def test_refuses_a_token_in_both_places
    error = assert_raises(ArgumentError) { Wardrik::Client.new(url: "http://wdk_a@wardrik.test", token: "wdk_b") }

    assert_match "both carry a token", error.message
  end

  def test_refuses_no_token
    assert_raises(ArgumentError) { Wardrik::Client.new(url: URL) }
  end

  def test_acts_for_a_user
    stub_request(:post, "#{URL}/v1/owners/me/agents")
      .with(headers: {"wardrik-user" => "cust_42"}, body: {name: "assistant", model: "m"})
      .to_return(json({"id" => "agt_1", "owner" => "shop-customers/@cust_42"}, status: 201))

    agent = client.as("cust_42").agents.create("me", name: "assistant", model: "m")

    assert_equal "agt_1", agent.id
    assert_equal "shop-customers/@cust_42", agent[:owner]
    assert_equal({id: "agt_1", owner: "shop-customers/@cust_42"}, agent.to_h)
  end

  def test_exports_a_persons_data_line_by_line
    body = [{"wardrik_personal_data" => 1, "person" => "shop/@cust_42"},
      {"type" => "secret", "name" => "SHOP_KEY", "kind" => "secret"},
      {"end" => true}].map { |line| "#{JSON.generate(line)}\n" }.join
    stub_request(:get, "#{URL}/v1/owners/me/data")
      .with(headers: {"wardrik-user" => "cust_42"})
      .to_return(status: 200, body: body, headers: {"content-type" => "application/x-ndjson"})

    lines = client.as("cust_42").export_data.to_a
    read = []
    client.as("cust_42").export_data { |line| read << line[:type] }

    assert_equal [{wardrik_personal_data: 1, person: "shop/@cust_42"}, {type: "secret", name: "SHOP_KEY", kind: "secret"}],
      lines.map(&:to_h)
    assert_equal [nil, "secret"], read
  end

  def test_refuses_an_export_without_its_last_line
    stub_request(:get, "#{URL}/v1/owners/me/data")
      .to_return(status: 200, body: "#{JSON.generate("wardrik_personal_data" => 1)}\n")

    error = assert_raises(Wardrik::APIConnectionError) { client.as("cust_42").export_data.to_a }
    assert_match "ended before its last line", error.message
  end

  def test_erases_a_persons_data
    stub_request(:delete, "#{URL}/v1/owners/me/data")
      .with(headers: {"wardrik-user" => "cust_42"})
      .to_return(json({"person" => "shop/@cust_42", "removed" => {"agents" => 1}, "kept" => []}))

    erasure = client.as("cust_42").erase_data

    assert_equal 1, erasure.removed.agents
    assert_empty erasure.kept
  end

  def test_retrieves_an_agent
    stub_request(:get, "#{URL}/v1/agents/support").to_return(json({"status" => "idle", "cursor" => "c1"}))

    assert_equal "idle", client.agents.retrieve("support").status
  end

  def test_pages_lazily
    stub_request(:get, "#{URL}/v1/agents?limit=1").to_return(json({"agents" => [{"id" => "a"}], "next" => "n1"}))
    page_two = stub_request(:get, "#{URL}/v1/agents?limit=1&after=n1").to_return(json({"agents" => [{"id" => "b"}], "next" => nil}))

    agents = client.agents.list(limit: 1)

    assert_equal ["a"], agents.first(1).map(&:id)
    assert_not_requested page_two
    assert_equal %w[a b], agents.map(&:id)
    refute agents.next_page.next_page?
  end

  def test_raises_the_error_of_the_status
    stub_request(:get, "#{URL}/v1/agents/nope")
      .to_return(json({"error" => {"type" => "not_found", "message" => "No agent nope."}}, status: 404, headers: {"request-id" => "req_1"}))

    error = assert_raises(Wardrik::NotFoundError) { client.agent("nope").read }
    assert_equal [404, "not_found", "req_1", "No agent nope."], [error.status, error.type, error.request_id, error.message]
    assert_kind_of Wardrik::APIError, error
  end

  def test_raises_for_a_body_that_isnt_an_error
    stub_request(:get, "#{URL}/v1/health").to_return(status: 502, body: "<html>Bad gateway</html>")

    error = assert_raises(Wardrik::InternalServerError) { client.health.check }
    assert_equal "unknown", error.type
  end

  def test_sends_a_request_again_after_a_503_with_retry_after
    busy = json({"error" => {"type" => "unavailable", "message" => "agt_1 is busy starting. Try again."}}, status: 503, headers: {"retry-after" => "0"})
    stub_request(:post, "#{URL}/v1/agents/agt_1/messages")
      .with(body: hash_including("id" => "msg_1"))
      .to_return(busy, json({"message" => {"id" => "msg_1", "cursor" => "c1"}}))

    asked = client.agent("agt_1").ask(content: "hi", id: "msg_1")

    assert_equal "c1", asked.cursor
    assert_requested :post, "#{URL}/v1/agents/agt_1/messages", times: 2
  end

  def test_raises_unavailable_after_its_retries
    busy = json({"error" => {"type" => "unavailable", "message" => "The store is busy."}}, status: 503, headers: {"retry-after" => "0"})
    stub_request(:get, "#{URL}/v1/health").to_return(busy)

    error = assert_raises(Wardrik::UnavailableError) { client(max_retries: 1).health.check }
    assert_equal [503, "unavailable"], [error.status, error.type]
    assert_kind_of Wardrik::InternalServerError, error
    assert_requested :get, "#{URL}/v1/health", times: 2
  end

  def test_doesnt_send_a_request_again_without_retry_after
    stub_request(:get, "#{URL}/v1/health").to_return(json({"error" => {"type" => "unavailable", "message" => "No."}}, status: 503))

    assert_raises(Wardrik::UnavailableError) { client.health.check }
    assert_requested :get, "#{URL}/v1/health", times: 1
  end

  def test_raises_a_connection_error
    stub_request(:get, "#{URL}/v1/health").to_raise(Errno::ECONNREFUSED)

    assert_raises(Wardrik::APIConnectionError) { client.health.check }
  end

  def test_raises_a_timeout_error
    stub_request(:get, "#{URL}/v1/health").to_timeout

    assert_raises(Wardrik::APITimeoutError) { client.health.check }
  end

  def test_sends_repeated_query_parameters_for_a_list
    stub_request(:get, "#{URL}/v1/interrupts?agents=a&agents=b").to_return(json({"interrupts" => [{"id" => "i1"}]}))

    assert_equal ["i1"], client.interrupts.list(agents: %w[a b]).map(&:id)
  end

  def test_runs_an_operation_by_its_id
    stub_request(:post, "#{URL}/v1/agents/support/conversations/C%201/messages")
      .with(body: {content: "Hi"}).to_return(json({"message" => {"id" => "m1", "cursor" => "c1"}}, status: 202))

    assert_equal "c1", client.run("agent.ask", agent: "support", conversation: "C 1", content: "Hi").cursor
  end

  def test_makes_conversation_ids
    assert_match(/\Aconv_[a-z2-7]{16}\z/, Wardrik.new_conversation_id)
  end
end
