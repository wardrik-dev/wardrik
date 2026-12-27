# frozen_string_literal: true

require "json"
require "openssl"

module Wardrik
  # Checks the requests that the daemon signs: event deliveries and notices. Each carries
  # `x-wardrik-signature: sha256=<hex>`, the HMAC-SHA256 of the raw body with the secret.
  #
  #   # In a Rails controller that receives the deployment's events:
  #   events = Wardrik::Webhook.read(request.raw_post, signature: request.headers["x-wardrik-signature"],
  #     secret: ENV.fetch("WARDRIK_EVENTS_SECRET"))
  module Webhook
    module_function

    # Returns whether `signature` is the signature of `payload`, the raw body, with `secret`.
    def valid?(payload, signature:, secret:)
      expected = "sha256=#{OpenSSL::HMAC.hexdigest("SHA256", secret, payload)}"
      OpenSSL.secure_compare(expected, signature.to_s)
    end

    # Returns the parsed body of a signed request: a list of CloudEvents for an event delivery, or
    # the notice for a notice. Raises a Wardrik::SignatureError if the signature doesn't match.
    def read(payload, signature:, secret:)
      raise SignatureError, "The x-wardrik-signature header doesn't match the body." unless valid?(payload, signature: signature, secret: secret)

      JSON.parse(payload)
    end
  end
end
