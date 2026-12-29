defmodule Wardrik.Failures do
  @moduledoc """
  Looks up the details of a failure from the key in its message, such as `fail_k3m9q2x7v4bnq5r`.
  Use it when a user reports a message that has a key.

  It works like the reference number on a web app's error page: the user sees a short sentence
  with a key, and you use the key to read what went wrong.
  [Events](https://hexdocs.pm/wardrik/events.html) shows where a run's failure and its message
  appear.

      Wardrik.Failures.get(scope, "fail_k3m9q2x7v4bnq5r")
      #=> {:ok, %Wardrik.Failure{key: "fail_k3m9q2x7v4bnq5r", reason: "%Finch.TransportError{...}"}}

  When `Wardrik.Reason` has no words for why something failed, its message gives a key. Wardrik
  keeps the failure for an hour, on the node where it happened. Your authorizer decides who may
  read failures, with the action `failure.read` on the deployment. Wardrik shows a key only where
  the failure happened, so your authorizer can allow anyone who has the key.
  """

  use Wardrik.Operations.Functions, prefix: "failures"
end
