defmodule WardrikComputer.Adapter do
  @moduledoc """
  Says where computers run: it creates them, runs commands in them and deletes them.
  `WardrikComputer.Sprites` and `WardrikComputer.Kubernetes` are ready to use. Implement this
  behaviour to run computers somewhere else.

      {WardrikComputer,
       name: MyApp.Computers,
       adapter: {WardrikComputer.Sprites, token: System.fetch_env!("SPRITES_TOKEN")},
       templates: [app: [image: "node:24-bookworm"]]}

  Each callback gets the options given with the adapter.

    * The adapter is the only record of which computers exist. `WardrikComputer` stores nothing.
    * Every callback is safe to repeat, because a call lost in a restart runs again.
    * Each callback except `c:list/1` and `c:delete/2` wakes the computer if it's asleep.
    * Return `{:error, message}` for a failure the model should read. Raise
      `WardrikComputer.Unavailable` for one that a retry may fix, such as a dropped connection.
  """

  alias WardrikComputer.Command
  alias WardrikComputer.Computer
  alias WardrikComputer.Entry
  alias WardrikComputer.File
  alias WardrikComputer.Output
  alias WardrikComputer.Service

  @typedoc "An adapter and its options."
  @type entry() :: {module(), opts :: term()}

  @doc """
  Creates the computer if it doesn't exist. Does nothing if it does.

  A new computer has run its template's `setup` and reaches only the template's `network`. Run
  `setup` with `WardrikComputer.Job`, and keep the result so the next computer starts from it.
  """
  @callback open(Computer.t(), opts :: term()) :: :ok | {:error, String.t()}

  @doc """
  Runs a command and waits for it. A command that fails is an `WardrikComputer.Output` with its
  exit status, not an error.

  Processes the command leaves behind keep running after it returns.
  """
  @callback run(id :: String.t(), Command.t(), opts :: term()) ::
              {:ok, Output.t()} | {:error, String.t()}

  @doc "Writes a file, with any directories it needs. Replaces one that's there."
  @callback write(id :: String.t(), File.t(), opts :: term()) :: :ok | {:error, String.t()}

  @doc "Starts a service, replacing one with the same name. Returns its URL."
  @callback serve(id :: String.t(), Service.t(), opts :: term()) ::
              {:ok, url :: String.t()} | {:error, String.t()}

  @doc "Deletes the computer and its files. Returns `:ok` if there's none."
  @callback delete(id :: String.t(), opts :: term()) :: :ok | {:error, String.t()}

  @doc "Lists the computers the adapter made, prepared ones included."
  @callback list(opts :: term()) :: {:ok, [Entry.t()]} | {:error, String.t()}
end
