defmodule Wardrik.Failures do
  @moduledoc """
  Reads failures that had no plain words, by the key their message gave.

  [Events](https://hexdocs.pm/wardrik/events.html) shows where a run's failure and its message
  appear.

      Wardrik.Failures.get(scope, "fail_k3m9q2x7v4bnq5r")
      #=> {:ok, %Wardrik.Failure{key: "fail_k3m9q2x7v4bnq5r", reason: "%Finch.TransportError{...}"}}

  When `Wardrik.Reason` has no words for why something failed, its message gives a key. Wardrik
  keeps the failure for an hour, on the node where it happened. Your authorizer decides
  `failure.read` on the deployment. The key is shown only where the failure was, so anyone who
  holds it may read the failure.
  """

  use Wardrik.Operations.Functions, prefix: "failures"
end
