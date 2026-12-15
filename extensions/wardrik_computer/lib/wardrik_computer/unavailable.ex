defmodule WardrikComputer.Unavailable do
  @moduledoc "Raised by an adapter when a request fails in a way that a retry may fix."
  defexception [:message]
end
