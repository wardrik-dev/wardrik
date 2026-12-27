defmodule Wardrik.Policy.AppRule do
  @moduledoc """
  An app rule: code in your app that decides a tool call before it runs. A policy names its app
  rules in `app_rules`:

      app_rules:
        refunds:
          tools: [stripe/create_refund]
          timeout: 2
          on_failure: ask

  Before a call to one of the app rule's tools runs, the deployment asks the app rule, and the app
  rule answers allow, ask or deny. The strictest decision of the policy and its app rules wins.

    * `tools` - the tools the app rule decides, by name or glob. `["*"]` by default.
    * `timeout` - how many seconds the deployment waits for an answer. `5` by default.
    * `on_failure` - what happens when the app rule can't answer, because nothing answers it,
      it answers too late, or its answer doesn't read:
      * `ask` - a person decides. This is the default.
      * `deny` - the call is refused.
      * `allow` - the call goes ahead as if the app rule allowed it. Only use `allow` for an app
        rule whose checks your tools repeat, because the call runs unchecked while your app is
        down.

  An app rule's allow decides only calls that no `allow`, `ask` or `deny` entry names, and never
  after the run has read content labelled `outside`. Then the policy decides as if the app rule
  had passed. An app rule that is unsure answers `ask`.

  A tool worker answers an app rule that it lists in `initialize`, or the deployment's broker
  answers one that its `app_rules` lists. See `Wardrik.Workers` and `Wardrik.Credentials.Broker`.
  The decision names the app rule in `:app_rule`, with the cause `:rule`.

  `explain` and `replay` don't ask app rules, so app rules don't change what they return. A call
  that resumes with a person's answer isn't asked about again.

  ## Answering app rules

  A module that answers app rules implements `c:decide/2`. The policy holds it as `:via`.
  """

  alias Wardrik.Policy.AppRule.Request
  alias Wardrik.Policy.Call
  alias Wardrik.Policy.Decision
  alias Wardrik.Policy.Name
  alias Wardrik.Policy.Read

  @outside "outside"
  @keys ~w(tools timeout on_failure)
  @failures %{"ask" => :ask, "deny" => :deny, "allow" => :allow}

  @enforce_keys [:name]
  defstruct [
    :name,
    tools: ["*"],
    timeout: 5_000,
    on_failure: :ask,
    via: {Wardrik.Policy.AppRule.Nobody, []}
  ]

  @type t() :: %__MODULE__{
          name: String.t(),
          tools: [String.t()],
          timeout: pos_integer(),
          on_failure: :ask | :deny | :allow,
          via: {module(), keyword()}
        }

  @doc """
  Asks an app rule about the call in `request`. `opts` are the module's own, with `:timeout`, the
  milliseconds to wait, added.

  Returns `{:ok, decision}`, or `{:error, reason}` with a plain reason when the app rule can't
  answer.
  """
  @callback decide(Request.t(), keyword()) ::
              {:ok, Wardrik.Policy.decision()} | {:error, String.t()}

  @doc false
  @spec decode(map()) :: {:ok, [t()]} | {:error, String.t()}
  def decode(rules) when is_map(rules) do
    rules
    |> Enum.sort()
    |> Enum.map(&decode_rule/1)
    |> Read.all()
  end

  def decode(_rules), do: {:error, "app_rules is a map of each app rule's name to its settings"}

  defp decode_rule({name, nil}), do: decode_rule({name, %{}})

  defp decode_rule({name, fields}) when is_binary(name) and is_map(fields) do
    with :ok <- Read.check_known(fields, @keys, "an app rule"),
         {:ok, tools} <- decode_tools(Map.get(fields, "tools", ["*"]), name),
         {:ok, timeout} <- decode_timeout(Map.get(fields, "timeout", 5), name),
         {:ok, on_failure} <- Read.choice(fields, "on_failure", @failures, :ask) do
      {:ok, %__MODULE__{name: name, tools: tools, timeout: timeout, on_failure: on_failure}}
    end
  end

  defp decode_rule({name, _fields}),
    do: {:error, "the app rule #{name} is a map of tools, timeout and on_failure"}

  defp decode_tools(tools, name) do
    if is_list(tools) and tools != [] and Enum.all?(tools, &is_binary/1),
      do: {:ok, tools},
      else: {:error, "the tools of the app rule #{name} are a list of tool names or globs"}
  end

  defp decode_timeout(seconds, _name) when is_number(seconds) and seconds > 0,
    do: {:ok, round(seconds * 1000)}

  defp decode_timeout(_seconds, name),
    do: {:error, "the timeout of the app rule #{name} is a number of seconds above 0"}

  @doc false
  @spec to_json([t()]) :: map() | nil
  def to_json([]), do: nil
  def to_json(rules), do: Map.new(rules, &encode_rule/1)

  defp encode_rule(%__MODULE__{} = rule) do
    {rule.name,
     %{
       "tools" => rule.tools,
       "timeout" => rule.timeout / 1000,
       "on_failure" => Atom.to_string(rule.on_failure)
     }}
  end

  @doc false
  @spec answer_with(t(), {module(), keyword()}) :: t()
  def answer_with(%__MODULE__{} = rule, via), do: %{rule | via: via}

  @doc false
  @spec weigh(Decision.t(), [t()], Call.t()) :: Decision.t()
  def weigh(%Decision{effect: :deny} = decision, _rules, _call), do: decision
  def weigh(decision, _rules, %Call{origin: nil}), do: decision

  def weigh(decision, rules, call) do
    rules
    |> Enum.filter(&names?(&1, call.name))
    |> Enum.reduce(decision, &weigh_one(&2, &1, call))
  end

  defp weigh_one(%Decision{effect: :deny} = decision, _rule, _call), do: decision

  defp weigh_one(decision, rule, call) do
    answer =
      rule
      |> ask(call)
      |> apply_trust(call)

    over(decision, build_decision(decision.policy, rule, answer))
  end

  defp names?(%__MODULE__{tools: tools}, name),
    do: Enum.any?(tools, &Name.match?(Name.glob(&1), name))

  defp ask(%__MODULE__{via: {module, opts}} = rule, call) do
    request = Request.new(rule.name, call)

    request
    |> module.decide(Keyword.put(opts, :timeout, rule.timeout))
    |> handle_failure(rule)
  end

  defp handle_failure({:ok, decision}, _rule), do: decision
  defp handle_failure({:error, reason}, rule), do: fail(rule.on_failure, rule.name, reason)

  defp fail(:ask, name, reason),
    do: {:ask, "The app rule #{name} couldn't answer (#{reason}), so a person decides."}

  defp fail(:deny, name, reason),
    do: {:deny, "The app rule #{name} couldn't answer (#{reason}), so the call is refused."}

  defp fail(:allow, _name, _reason), do: :allow

  defp apply_trust(:allow, %Call{labels: labels}),
    do: if(@outside in labels, do: :pass, else: :allow)

  defp apply_trust(answer, _call), do: answer

  defp build_decision(_policy, _rule, :pass), do: :pass

  defp build_decision(policy, rule, :allow),
    do: %Decision{effect: :allow, cause: :rule, app_rule: rule.name, policy: policy}

  defp build_decision(policy, rule, {effect, message}),
    do: %Decision{
      effect: effect,
      message: message,
      cause: :rule,
      app_rule: rule.name,
      policy: policy
    }

  defp over(decision, :pass), do: decision
  defp over(%Decision{cause: :no_rule}, %Decision{effect: :allow} = ruled), do: ruled
  defp over(decision, %Decision{effect: :allow}), do: decision
  defp over(decision, ruled), do: Decision.strictest([decision, ruled])
end
