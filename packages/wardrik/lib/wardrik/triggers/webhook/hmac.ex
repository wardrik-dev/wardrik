defmodule Wardrik.Triggers.Webhook.Hmac do
  @moduledoc """
  Checks that a webhook's request came from the service, when the service signs its requests with
  an HMAC.

  A webhook trigger asks an agent when a service sends a request. The signature proves which
  service sent the request. `Wardrik.Triggers.Webhook` lists the other ways to check one, and
  [Triggers](triggers.md) introduces webhooks.

      %Wardrik.Triggers.Webhook.Hmac{header: "X-Hub-Signature-256", prefix: "sha256="}

  The service computes the HMAC-SHA256 of the request's raw body, keyed with the trigger's secret,
  and sends it as lower-case hexadecimal in a header. The request verifies when that header holds
  `prefix` followed by the same signature.

  ## Fields

    * `:header` - the name of the header that holds the signature, from the service's documentation.
      The name is matched without regard to case.
    * `:prefix` - the text that comes before the signature in the header, such as `"sha256="`.
      Defaults to `""`, for a header that holds only the signature.
  """

  @enforce_keys [:header]
  defstruct [:header, prefix: ""]

  @type t() :: %__MODULE__{header: String.t(), prefix: String.t()}
end
