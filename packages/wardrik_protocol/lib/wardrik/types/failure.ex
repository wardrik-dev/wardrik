defmodule Wardrik.Failure do
  @moduledoc """
  A failure that had no plain words, which `Wardrik.Failures.get/2` reads.

  `Wardrik.Error` is how an operation's own failure is returned.
  [Events](https://hexdocs.pm/wardrik/events.html) shows where a run's failure appears.

    * `:key` - its key from its message.
    * `:at` - when it happened.
    * `:reason` - its reason as text, shortened, with values that look like secrets removed.
  """

  use Wardrik.Type,
    schema: ["failure"],
    fields: [key: "key", at: {"at", :datetime}, reason: "reason"]
end
