defmodule Wardrik.Failure do
  @moduledoc """
  A failure that had no plain words, as `Wardrik.Failures.get/2` reads it.

    * `:key` - its key, as its message gave it.
    * `:at` - when it happened.
    * `:reason` - its reason as text, shortened, with values that look like secrets removed.
  """

  use Wardrik.Type,
    schema: ["failure"],
    fields: [key: "key", at: {"at", :datetime}, reason: "reason"]
end
