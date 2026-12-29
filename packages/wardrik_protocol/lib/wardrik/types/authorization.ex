defmodule Wardrik.Authorization do
  @moduledoc """
  The place where a person signs in for a call that waits on it: the `url`, and the `code` for a
  device sign-in.

  `Wardrik.Agent.authorization/2` returns it.
  [Credentials](https://hexdocs.pm/wardrik/credentials.html) introduces sign-in.
  """

  use Wardrik.Type, schema: ["authorization"], fields: [url: "url", code: "code"]
end
