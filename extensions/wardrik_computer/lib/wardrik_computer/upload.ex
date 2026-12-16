defmodule WardrikComputer.Upload do
  @moduledoc """
  Where a computer puts one file, and where people then open it.

    * `url` - takes the file in a `PUT` request, with no other key. It should stop working soon.
    * `headers` - the headers the request must have.
    * `link` - opens the file.
    * `expires_at` - when the storage deletes the file, or `nil` if it keeps the file.
  """

  @enforce_keys [:url, :link]
  defstruct [:url, :link, :expires_at, headers: []]

  @type t() :: %__MODULE__{
          url: String.t(),
          link: String.t(),
          expires_at: DateTime.t() | nil,
          headers: [{String.t(), String.t()}]
        }
end
