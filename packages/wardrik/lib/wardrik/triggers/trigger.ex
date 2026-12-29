defmodule Wardrik.Triggers.Trigger do
  @moduledoc """
  A trigger: when to ask an agent, and what. Decoded from a map with string keys.

  [Triggers](triggers.md) introduces triggers.

      {:ok, trigger} =
        Wardrik.Triggers.Trigger.decode(%{
          "name" => "daily",
          "every" => "0 9 * * *",
          "timezone" => "America/Los_Angeles",
          "prompt" => "Write today's update."
        })

  A trigger has one of `every`, `at` or `webhook`, and `prompt` or `prompt_file`. A trigger with
  `every` can also poll one source, named by the source's key. It then asks the agent only when
  the source finds something new.

  ## Keys

    * `every` - a cron expression, such as `"0 9 * * 1"` or `"@daily"`, or an interval of at least
      a minute, such as `"30m"`, `"2h"` or `"1d"`.
    * `at` - a single time, such as `"2026-11-17T09:00"` in `timezone`, or
      `"2026-11-17T17:00:00Z"` with an offset and no `timezone`. It runs once.
    * `webhook` - `%{"secret" => "${NAME}", "verify" => "shared"}`. `verify` is `"shared"`
      (default), `"standard"` or `"hmac"`. With `"hmac"`, `header` names the header that holds
      the signature, and the optional `prefix` is the text before the signature in that header,
      such as `"sha256="`. With `when`, an expression on `event`, the request's JSON body, the agent
      is asked only about requests for which the expression is true. For example,
      `"event.action == 'completed'"`. See `Wardrik.Expression` and `Wardrik.Triggers.Webhook`.
    * `prompt` - what the agent is asked.
    * `prompt_file` - a file the agent is told to read and follow.
    * `name` - no `/`, `:` or whitespace. Defaults to `trigger-1`, `trigger-2`, ... by position.
    * `timezone` - the zone a cron expression or `at` is read in. Defaults to `decode/2`'s
      `:timezone`.
    * `overlap` - what a run does while the agent is busy. `"skip"` leaves it alone, `"queue"` asks
      anyway, and `"settle"` cancels a turn waiting on an answer nobody gave, then asks, and skips
      otherwise. Defaults to `"skip"`, or `"queue"` for `at` or a webhook.
    * `missed` - `"run_once"` (default) runs once after missed runs. `"skip"` drops them.
    * `jitter` - up to this many seconds added to each run. Defaults to `0`.
    * `max_failures` - pauses the trigger after this many failed runs in a row. A run fails when
      its source can't be polled or the agent can't be asked. Unset, it never pauses itself. See
      `Wardrik.Triggers.resume/2`.
    * `feed` - an RSS or Atom feed URL, or a list of them. Asks only about new entries. See
      `Wardrik.Triggers.Feed`.
    * `history` - what each run sees of the agent's earlier messages. `"keep"` (default) asks in
      the agent's conversation, so each run sees the runs and messages before it. `"clear"` asks
      each run in a conversation of its own, so each run starts with no history. A trigger with
      `"clear"` has no `ask_in`.
    * `ask_in` - the ID of the conversation each run asks in. Unset, runs ask in the agent's main
      conversation.

  Every other source given to `decode/2` adds a key of its own. See `Wardrik.Triggers.Source`.
  """

  alias Wardrik.Expression
  alias Wardrik.Triggers.Clock
  alias Wardrik.Triggers.Conditions
  alias Wardrik.Triggers.Feed
  alias Wardrik.Triggers.Polled
  alias Wardrik.Triggers.Webhook.Hmac

  @enforce_keys [:name, :prompt]
  defstruct [
    :name,
    :every,
    :at,
    :clock,
    :prompt,
    :prompt_file,
    :webhook,
    :ask_in,
    :polled,
    :max_failures,
    timezone: "Etc/UTC",
    overlap: :skip,
    missed: :run_once,
    history: :keep,
    jitter: 0
  ]

  @type t() :: %__MODULE__{
          name: String.t(),
          every: String.t() | nil,
          at: String.t() | nil,
          clock: Clock.t() | nil,
          prompt: String.t() | nil,
          prompt_file: String.t() | nil,
          webhook:
            %{
              secret: String.t(),
              verify: :shared | :standard | Hmac.t(),
              when: Expression.t()
            }
            | nil,
          ask_in: String.t() | nil,
          polled: Polled.t() | nil,
          max_failures: pos_integer() | nil,
          timezone: String.t(),
          overlap: :skip | :queue | :settle,
          missed: :run_once | :skip,
          history: :keep | :clear,
          jitter: non_neg_integer()
        }

  @typedoc "How a run went. Matches the protocol's `trigger.fired` status."
  @type status() :: :asked | :nothing_new | :unmatched | :busy | :no_agent | :missed | :failed

  @keys ~w(name every at timezone prompt prompt_file overlap missed jitter max_failures webhook
             ask_in history)
  @overlaps %{"skip" => :skip, "queue" => :queue, "settle" => :settle}
  @missed %{"run_once" => :run_once, "skip" => :skip}
  @histories %{"keep" => :keep, "clear" => :clear}
  @verifies %{"shared" => :shared, "standard" => :standard, "hmac" => :hmac}

  @doc """
  Decodes a trigger. Without a `"name"`, it's named `trigger-<index>`.

  Returns `{:error, message}` for an unknown key or invalid value.

  ## Options

    * `:sources` - the `Wardrik.Triggers.Source`s a trigger may poll, each as `{module, opts}`
      and read by its key. Defaults to `[{Wardrik.Triggers.Feed, []}]`.
    * `:index` - the trigger's position, for its default name. Defaults to `1`.
    * `:timezone` - the zone for a trigger without a `"timezone"` of its own, such as its agent's.
      Defaults to `"Etc/UTC"`.
  """
  @spec decode(map(),
          sources: [{module(), keyword()}],
          index: pos_integer(),
          timezone: String.t()
        ) ::
          {:ok, t()} | {:error, String.t()}
  def decode(fields, opts \\ [])

  def decode(fields, opts) when is_map(fields) do
    sources = Keyword.get(opts, :sources, [{Feed, []}])
    index = Keyword.get(opts, :index, 1)
    zone = Keyword.get(opts, :timezone, "Etc/UTC")

    with :ok <- check_keys(fields, sources),
         {:ok, name} <- name(Map.get(fields, "name", "trigger-#{index}")),
         {:ok, webhook} <- webhook(fields["webhook"]),
         {:ok, clock} <- clock(fields["every"], fields["at"], webhook),
         :ok <- timezone(fields, clock),
         :ok <- prompt(fields),
         {:ok, overlap} <- choice(fields, "overlap", @overlaps, default_overlap(clock, webhook)),
         {:ok, missed} <- choice(fields, "missed", @missed, :run_once),
         {:ok, polled} <- read_source(fields, sources, clock),
         :ok <- ask_in(fields["ask_in"]),
         {:ok, history} <- choice(fields, "history", @histories, :keep),
         :ok <- check_history(history, fields["ask_in"]),
         :ok <- max_failures(fields["max_failures"]) do
      {:ok,
       %__MODULE__{
         name: name,
         every: fields["every"],
         at: fields["at"],
         clock: clock,
         prompt: fields["prompt"],
         prompt_file: fields["prompt_file"],
         webhook: webhook,
         ask_in: fields["ask_in"],
         timezone: Map.get(fields, "timezone", zone),
         overlap: overlap,
         missed: missed,
         history: history,
         jitter: Map.get(fields, "jitter", 0),
         max_failures: fields["max_failures"],
         polled: polled
       }}
    end
  end

  def decode(_fields, _opts), do: {:error, "a trigger is a map of #{Enum.join(@keys, ", ")}"}

  @doc """
  Encodes the trigger as a map with string keys, leaving out unset keys.

  The map leaves out the time zone when the zone is UTC, and when `at` has an offset, because a time
  with an offset reads the same in every zone.
  """
  @spec encode(t()) :: map()
  def encode(%__MODULE__{} = trigger) do
    fields = %{
      "name" => trigger.name,
      "every" => trigger.every,
      "at" => trigger.at,
      "timezone" => encode_zone(trigger),
      "prompt" => trigger.prompt,
      "prompt_file" => trigger.prompt_file,
      "overlap" => Atom.to_string(trigger.overlap),
      "missed" => Atom.to_string(trigger.missed),
      "jitter" => if(trigger.jitter > 0, do: trigger.jitter),
      "max_failures" => trigger.max_failures,
      "webhook" => encode_webhook(trigger.webhook),
      "ask_in" => trigger.ask_in,
      "history" => encode_history(trigger.history)
    }

    source_fields = encode_source(trigger.polled)

    fields
    |> Map.merge(source_fields)
    |> Map.reject(fn {_key, value} -> is_nil(value) end)
  end

  defp check_keys(fields, sources) do
    allowed = Enum.map(sources, &source_key/1) ++ @keys

    case Map.keys(fields) -- allowed do
      [] -> :ok
      [key | _rest] -> {:error, "#{key} is not a setting of a trigger"}
    end
  end

  defp read_source(fields, sources, clock) do
    named = Enum.filter(sources, &names_source?(fields, &1))

    case named do
      [] ->
        {:ok, nil}

      [source] ->
        key = source_key(source)
        value = Map.fetch!(fields, key)
        decode_source(source, value, clock)

      several ->
        keys = Enum.map_join(several, " and ", &source_key/1)
        {:error, "a trigger polls only one of #{keys}"}
    end
  end

  defp decode_source(source, _value, {:at, _at}),
    do: {:error, "a trigger with at has no #{source_key(source)}"}

  defp decode_source(source, _value, nil),
    do: {:error, "a trigger with #{source_key(source)} needs every"}

  defp decode_source({module, opts} = source, value, _every) do
    with {:ok, settings} <- module.decode(value, opts),
         do: {:ok, %Polled{source: source, settings: settings}}
  end

  defp encode_source(nil), do: %{}

  defp encode_source(%Polled{source: {module, opts} = source, settings: settings}) do
    key = source_key(source)
    value = module.encode(settings, opts)
    %{key => value}
  end

  defp source_key({module, opts}), do: module.key(opts)

  defp names_source?(fields, source) do
    key = source_key(source)
    Map.has_key?(fields, key)
  end

  defp name(name) when is_binary(name) do
    if Regex.match?(~r/^[^\/:\s]+$/, name),
      do: {:ok, name},
      else: {:error, "a trigger's name holds no /, : or whitespace"}
  end

  defp name(_name), do: {:error, "a trigger's name is text"}

  defp ask_in(nil), do: :ok
  defp ask_in(conversation) when is_binary(conversation) and conversation != "", do: :ok
  defp ask_in(_conversation), do: {:error, "ask_in is a conversation's ID given as text"}

  defp check_history(:clear, conversation) when is_binary(conversation),
    do:
      {:error,
       "a trigger with history clear asks each run in a new conversation, so it has no ask_in"}

  defp check_history(_history, _conversation), do: :ok

  defp encode_zone(%__MODULE__{timezone: "Etc/UTC"}), do: nil

  defp encode_zone(trigger) do
    if Clock.instant?(trigger.clock),
      do: nil,
      else: trigger.timezone
  end

  defp encode_history(:keep), do: nil
  defp encode_history(:clear), do: "clear"

  defp max_failures(nil), do: :ok
  defp max_failures(count) when is_integer(count) and count > 0, do: :ok
  defp max_failures(_count), do: {:error, "max_failures is a whole number, 1 or more"}

  defp webhook(nil), do: {:ok, nil}

  defp webhook(%{"secret" => "${" <> _rest = secret} = fields) do
    with {:ok, scheme} <- choice(fields, "verify", @verifies, :shared),
         {:ok, verify} <- read_verify(scheme, fields),
         {:ok, expression} <- parse_when(Map.get(fields, "when", "true")),
         do: {:ok, %{secret: secret, verify: verify, when: expression}}
  end

  defp webhook(_fields), do: {:error, "a webhook names its secret in the form ${NAME}"}

  defp read_verify(:hmac, %{"header" => header} = fields)
       when is_binary(header) and header != "" do
    fields
    |> Map.get("prefix", "")
    |> build_hmac(header)
  end

  defp read_verify(:hmac, _fields),
    do: {:error, "a webhook with verify hmac names the header that holds the signature"}

  defp read_verify(scheme, _fields), do: {:ok, scheme}

  defp build_hmac(prefix, header) when is_binary(prefix),
    do: {:ok, %Hmac{header: header, prefix: prefix}}

  defp build_hmac(_prefix, _header), do: {:error, "a webhook's prefix is text, such as sha256="}

  defp parse_when(text) when is_binary(text) do
    case Expression.parse(text, ["event"]) do
      {:ok, expression} -> {:ok, expression}
      {:error, why} -> explain_when(text, why)
    end
  end

  defp parse_when(texts) when is_list(texts),
    do: explain_when(texts, "it's one expression, not a list")

  defp parse_when(_when), do: {:error, "a webhook's when is an expression given as text"}

  defp explain_when(old, why) do
    case Conditions.rewrite(old) do
      {:ok, expression} ->
        {:error,
         "a webhook's when is an expression on event. Write this one as #{inspect(expression)}"}

      :error ->
        {:error, "a webhook's when doesn't read: #{why}"}
    end
  end

  defp clock(nil, nil, nil), do: {:error, "a trigger has every, at, or a webhook"}
  defp clock(nil, nil, _webhook), do: {:ok, nil}
  defp clock(every, nil, nil) when is_binary(every), do: Clock.parse(every)
  defp clock(_every, nil, nil), do: {:error, "every is a cron expression or an interval"}
  defp clock(nil, at, nil), do: Clock.parse_at(at)
  defp clock(_every, _at, _webhook), do: {:error, "a trigger has one of every, at or a webhook"}

  defp timezone(%{"timezone" => timezone}, clock) do
    cond do
      not (is_binary(timezone) and Clock.zone?(timezone)) ->
        {:error, "#{inspect(timezone)} is not a time zone"}

      Clock.instant?(clock) ->
        {:error, "at has an offset, so it takes no timezone"}

      true ->
        :ok
    end
  end

  defp timezone(_fields, _clock), do: :ok

  defp prompt(%{"prompt" => prompt}) when is_binary(prompt), do: :ok
  defp prompt(%{"prompt_file" => file}) when is_binary(file), do: :ok
  defp prompt(_fields), do: {:error, "a trigger has a prompt or a prompt_file"}

  defp default_overlap({:at, _at}, _webhook), do: :queue
  defp default_overlap(_clock, nil), do: :skip
  defp default_overlap(_clock, _webhook), do: :queue

  defp choice(fields, key, choices, default) do
    case Map.fetch(fields, key) do
      :error -> {:ok, default}
      {:ok, value} -> choose(Map.fetch(choices, value), key, choices)
    end
  end

  defp choose({:ok, atom}, _key, _choices), do: {:ok, atom}

  defp choose(:error, key, choices),
    do: {:error, "#{key} is one of #{Enum.map_join(choices, ", ", fn {name, _atom} -> name end)}"}

  defp encode_webhook(nil), do: nil

  defp encode_webhook(%{secret: secret, verify: verify, when: expression}) do
    verify
    |> encode_verify()
    |> Map.put("secret", secret)
    |> put_when(expression)
  end

  defp encode_verify(%Hmac{header: header, prefix: ""}),
    do: %{"verify" => "hmac", "header" => header}

  defp encode_verify(%Hmac{header: header, prefix: prefix}),
    do: %{"verify" => "hmac", "header" => header, "prefix" => prefix}

  defp encode_verify(scheme), do: %{"verify" => Atom.to_string(scheme)}

  defp put_when(fields, %Expression{text: "true"}), do: fields
  defp put_when(fields, %Expression{text: text}), do: Map.put(fields, "when", text)
end
