# frozen_string_literal: true

require "test_helper"

class WebhookTest < Minitest::Test
  SECRET = "shh"
  BODY = '[{"id":"e1","type":"wardrik.run.completed"}]'

  def signature = "sha256=#{OpenSSL::HMAC.hexdigest("SHA256", SECRET, BODY)}"

  def test_reads_a_signed_body
    assert_equal [{"id" => "e1", "type" => "wardrik.run.completed"}], Wardrik::Webhook.read(BODY, signature: signature, secret: SECRET)
  end

  def test_refuses_a_body_whose_signature_doesnt_match
    assert_raises(Wardrik::SignatureError) { Wardrik::Webhook.read("#{BODY} ", signature: signature, secret: SECRET) }
    refute Wardrik::Webhook.valid?(BODY, signature: nil, secret: SECRET)
  end
end
