defmodule Wardrik.Notify do
  @schema NimbleOptions.new!(
            targets: [
              type:
                {:list, {:tuple, [{:or, [:atom, :string]}, {:tuple, [:atom, :keyword_list]}]}},
              default: [],
              doc: "Targets by name, each a `{module, opts}` tuple."
            ],
            retries: [
              type: :keyword_list,
              default: [attempts: 3, max_wait: 10_000],
              doc: "How failed deliveries retry. See `WardrikCore.Retry`."
            ]
          )

  # The moduledoc lists the options from the schema above.
  # credo:disable-for-next-line Credo.Check.Readability.StrictModuleLayout
  @moduledoc """
  Tells people when an agent needs them, such as when a refund waits for an approval or a scheduled run
  fails.

  Agents often work when nobody is watching. A notice does the job of a notification email in a web app:
  it goes to a chat room, a webhook or another agent, and says what happened.

  First name the places that notices can go, called targets, in Wardrik's `:notify` option:

      # Wardrik's options
      notify: [
        targets: [
          audit: {Wardrik.Notify.Webhook, url: "https://hooks.example.com/wardrik", secret: {:secret, "HOOK_SECRET"}},
          ops: {Wardrik.Notify.Room, channel: "slack", room: "#ops"}
        ]
      ]

  A definition routes its notices with `notify`:

      notify: "ops"
      notify: "slack:#updates"
      notify: ["ops", "slack:#updates"]
      notify: %{to: ["ops"], on: ["finished"]}
      notify: %{to: ["ops"], on: ["finished"], judge: %{question: "Would the owner want this now?"}}
      notify: [%{to: ["ops"], on: ["parked", "failed"]}, %{to: ["lead"], on: ["finished"]}]

    * A list of routes sends each route's events to its own targets. A target two routes name is
      notified once.
    * `on` defaults to `["parked", "failed"]`.
    * `finished` notifies of turns nobody asked for: those a trigger or another agent's notice
      started. A turn a person or agent asked for already answered them, so it notifies no one.
    * A finished turn whose answer ends in a line with only `NO_REPLY` notifies no one. See
      `Wardrik.Reply.quiet?/1`.
    * `judge` asks `model` (default `"typesafe:jev-latest"`) the `question` about each finished
      turn's answer and the conversation's digest. The answer is sent if the probability of yes is
      at least `send` (default `0.5`). Otherwise it is held and `wardrik.notice.held` is recorded.
      Parked and failed notices are always sent. An answer the model can't judge is sent.
    * The judge runs as the agent's step `notify`. Each call is recorded as
      `wardrik.evaluation.completed`, with its answers and cost, which counts toward the agent's
      spending.
    * An agent reaches only the targets `Wardrik.Resolved`'s `:notify` gives it.
    * Your resolver can also give a target of its own in a `{module, opts}` tuple, with secrets as
      values.
    * The node an agent runs on notifies of it, retrying with the `:retries` settings. A notice
      whose node stops first is lost; `interrupts.list` still shows what waits. Notices that
      repeat differ by agent, kind and `at`.

  ## Options

  #{NimbleOptions.docs(@schema)}
  """

  alias Wardrik.Error
  alias Wardrik.Notice
  alias Wardrik.Notify.Judge
  alias Wardrik.Notify.Room
  alias Wardrik.Notify.Route

  @passed [wardrik: [type: :atom], target: [type: :string]]

  @doc """
  Sends `notice`. Returns `{:skip, why}` not to send it, or `{:error, reason}` to retry.

  `opts` are the target's own, plus `:wardrik` and `:target`.
  """
  @callback deliver(Notice.t(), opts :: keyword()) :: :ok | {:skip, String.t()} | {:error, term()}

  @doc """
  Returns the target's options as a `NimbleOptions` schema. Wardrik checks them as it starts.

  Allow `{:secret, name}` where an option takes a secret.
  """
  @callback schema() :: keyword()

  @optional_callbacks schema: 0

  @doc """
  Returns the `:notify` option's checked targets and retries. Raises `ArgumentError` on a bad target.
  """
  @spec settings(keyword() | nil) :: %{
          targets: %{String.t() => {module(), keyword()}},
          retries: keyword()
        }
  def settings(nil), do: settings([])

  def settings(opts) do
    opts = NimbleOptions.validate!(opts, @schema)

    %{targets: Map.new(opts[:targets], &handle_check/1), retries: opts[:retries]}
  end

  defp handle_check({name, {module, opts}}) do
    name = to_string(name)
    {name, {module, handle_check(name, module, opts)}}
  end

  defp handle_check(name, module, opts) do
    with true <- Code.ensure_loaded?(module) and function_exported?(module, :schema, 0),
         {:error, error} <- NimbleOptions.validate(opts, module.schema() ++ @passed) do
      raise ArgumentError,
            "The notify target #{name}'s options are invalid: #{Exception.message(error)}"
    else
      {:ok, opts} -> opts
      false -> opts
    end
  end

  @doc """
  Checks a `{module, opts}` target against its `c:schema/0`. Returns it with defaults, or why not.
  """
  @spec validate_target(term()) :: {:ok, {module(), keyword()}} | {:error, String.t()}
  def validate_target({module, opts}) when is_atom(module) and is_list(opts) do
    with true <- Code.ensure_loaded?(module) and function_exported?(module, :deliver, 2),
         :ok <- find_unsealed(opts),
         {:ok, opts} <- options(module, opts) do
      {:ok, {module, opts}}
    else
      false -> {:error, "#{inspect(module)} isn't a notify target"}
      {:error, %NimbleOptions.ValidationError{} = error} -> {:error, Exception.message(error)}
      {:error, why} -> {:error, why}
    end
  end

  def validate_target(other),
    do: {:error, "#{inspect(other)} isn't a target's name or {module, opts}"}

  defp find_unsealed(opts) do
    case Enum.find(opts, &match?({_key, {:secret, _name}}, &1)) do
      nil -> :ok
      {key, _secret} -> {:error, "its #{key} names a secret, which isn't read: give the secret"}
    end
  end

  defp options(module, opts) do
    if function_exported?(module, :schema, 0),
      do: NimbleOptions.validate(opts, module.schema()),
      else: {:ok, opts}
  end

  @doc """
  Returns the routes in `definition`'s `notify`.

      Wardrik.Notify.routes(%{"notify" => "ops"})
      #=> [%Wardrik.Notify.Route{to: ["ops"], on: [:parked, :failed], judge: nil}]
  """
  @spec routes(map()) :: [Route.t()]
  def routes(%{"notify" => notify}), do: read_routes(notify)
  def routes(_definition), do: []

  defp read_routes(%{} = route), do: [read_route(route)]
  defp read_routes([%{} | _routes] = routes), do: Enum.map(routes, &read_route/1)
  defp read_routes(to), do: [%Route{to: List.wrap(to), on: [:parked, :failed]}]

  defp read_route(%{"to" => to} = route) do
    kinds = Map.get(route, "on", ~w(parked failed))
    %Route{to: List.wrap(to), on: Enum.map(kinds, &kind/1), judge: Judge.read(route["judge"])}
  end

  defp kind("parked"), do: :parked
  defp kind("failed"), do: :failed
  defp kind("finished"), do: :finished

  @doc """
  Returns `:ok` if every place `definition` routes to is in `notify` or is a channel's room.
  """
  @spec check(Wardrik.t(), Wardrik.Resolved.notify(), map()) :: :ok | {:error, Error.t()}
  def check(wardrik, notify, definition) do
    definition
    |> routes()
    |> Enum.flat_map(& &1.to)
    |> Enum.find_value(:ok, &refuse(wardrik, notify, &1))
  end

  defp refuse(wardrik, notify, name) do
    case place(wardrik, notify, name) do
      :error ->
        {:error,
         Error.new(
           :invalid_request,
           "There's no notify target #{name} here, nor a channel that posts in it."
         )}

      _place ->
        nil
    end
  end

  @doc """
  Sends `notice` to the resolved target or channel room `name`. `{:skip, why}` if there's none.
  """
  @spec deliver(Wardrik.t(), String.t(), Notice.t()) ::
          :ok | {:skip, String.t()} | {:error, term()}
  def deliver(wardrik, name, notice) do
    with {:ok, resolved} <- Wardrik.Resolver.resolve_current(wardrik, notice.agent) do
      deliver_to_target(wardrik, place(wardrik, resolved.notify, name), notice)
    end
  end

  defp deliver_to_target(wardrik, {:room, channel, room}, notice),
    do: Room.deliver(notice, wardrik: wardrik.name, channel: channel, room: room)

  defp deliver_to_target(wardrik, {:configured, name, {module, opts}}, notice),
    do:
      module.deliver(
        notice,
        [wardrik: wardrik.name, target: name] ++
          Wardrik.Vault.Lookup.resolve_secrets(wardrik, "the target #{name}", opts)
      )

  # Your app's own target holds its secrets itself: the deployment's aren't read for it.
  defp deliver_to_target(wardrik, {:given, name, {module, opts}}, notice),
    do: module.deliver(notice, [wardrik: wardrik.name, target: name] ++ opts)

  defp deliver_to_target(_wardrik, :error, _notice),
    do: {:skip, "which isn't a target or a channel's room here"}

  defp place(wardrik, notify, name) do
    case Map.fetch(notify, name) do
      {:ok, {_module, _opts} = target} -> {:given, name, target}
      {:ok, key} -> configure(wardrik, key, name)
      :error -> room(wardrik, name)
    end
  end

  defp configure(wardrik, key, name) do
    case Map.fetch(wardrik.notify.targets, key) do
      {:ok, target} -> {:configured, key, target}
      :error -> room(wardrik, name)
    end
  end

  defp room(wardrik, name) do
    with [channel, room] <- String.split(name, ":", parts: 2),
         {:ok, _channel} <- Wardrik.Operations.Channels.find(wardrik, channel),
         true <- room != "" do
      {:room, channel, room}
    else
      _neither -> :error
    end
  end
end
