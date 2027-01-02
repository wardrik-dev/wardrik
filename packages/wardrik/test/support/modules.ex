defmodule Wardrik.Test.Modules do
  @moduledoc """
  Loads modules before the tests start.

  The VM loads a module when something first calls it, one module at a time. When the suite starts,
  every test waits in that queue at once, and a first HTTP request can wait for longer than its
  client's timeout.
  """

  @doc "Loads the modules of each application that is started."
  @spec load_started() :: :ok
  def load_started do
    Application.started_applications()
    |> Enum.flat_map(fn {app, _description, _version} -> Application.spec(app, :modules) end)
    |> Code.ensure_all_loaded()

    :ok
  end
end
