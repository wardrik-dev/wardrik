defmodule Wardrik.Policy do
  @moduledoc """
  Decides each tool call an agent makes: run it, ask a person first, or refuse it.

      iex> policy =
      ...>   Wardrik.Policy.new!(
      ...>     allow: ["web_search", "write_file(notes/*)"],
      ...>     ask: %{"books/create_bill(amount >= 1000)" => "A bill this size needs a person."},
      ...>     deny: ["shell/*"]
      ...>   )
      iex> Wardrik.Policy.decide(policy, "web_search")
      :allow
      iex> Wardrik.Policy.decide(policy, "books__create_bill", arguments: %{"amount" => 9400})
      {:ask, "A bill this size needs a person."}
      iex> Wardrik.Policy.explain(policy, "shell__exec")
      %Wardrik.Policy.Decision{
        effect: :deny,
        message: "shell/exec is not allowed for this agent.",
        rule: "shell/*",
        cause: :rule
      }

  The strictest rule wins: deny, then ask, then allow.

  ## Keys

    * `:allow` - patterns that run.
    * `:ask` - patterns that wait for a person. A map of pattern to message sets the prompt.
    * `:deny` - patterns that are refused. A map of pattern to message sets the refusal.
    * `:allow_after` - a map of label to patterns that stay allowed after the run reads content
      with that label.
    * `:default` - for calls no rule names: `:allow`, `:ask`, `:deny`, or a list by annotation.
      `:allow` by default.
    * `:budget` - see `Wardrik.Policy.Budget`.
    * `:judge` - see `Wardrik.Policy.Judge`.
    * `:app_rules` - code in your app that decides calls. See `Wardrik.Policy.AppRule`.

  ## Patterns

      "web_search"                            # one tool
      "github/*"                              # every tool from the github MCP server
      "write_file(notes/*)"                   # what the call acts on, given as :resources
      "books/create_bill(amount >= 1000)"     # an argument; =, !=, >, >=, < and <=
      "email/send(to != *@acme.com)"          # commas join conditions that must all hold

  An MCP tool named `github__create_issue` also matches as `github/create_issue`.

  ## Defaults by annotation

      iex> policy =
      ...>   Wardrik.Policy.new!(
      ...>     allow: ["write_file(notes/*)"],
      ...>     default: [read_only: :allow, else: :ask]
      ...>   )
      iex> Wardrik.Policy.decide(policy, "write_file", resources: ["secrets/key"])
      {:ask, "write_file needs your approval."}
      iex> Wardrik.Policy.decide(policy, "read_file", annotations: %{read_only: true})
      :allow

  ## Policy files

      iex> {:ok, policy} =
      ...>   Wardrik.Policy.decode(%{"deny" => ["email/send(to != *@acme.com)"], "default" => "ask"})
      iex> Wardrik.Policy.decide(policy, "email__send", arguments: %{"to" => "x@evil.example"})
      {:deny, "email/send is not allowed for this agent."}

  ## Content from outside

  Once a run carries the `"outside"` label, a call to a tool annotated `gated: true` asks a person,
  even if a rule allows it. `allow_after` keeps it allowed:

      iex> policy =
      ...>   Wardrik.Policy.new!(
      ...>     allow: ["linear/*"],
      ...>     allow_after: %{"outside" => ["github/add_labels"]}
      ...>   )
      iex> gated = %{gated: true}
      iex> Wardrik.Policy.decide(policy, "linear__create_issue", annotations: gated, labels: ["outside"])
      {:ask, "linear/create_issue is allowed, but this run has read content from outside, which may be what asked for it."}
      iex> Wardrik.Policy.decide(policy, "github__add_labels", annotations: gated, labels: ["outside"])
      :allow

  Any label `allow_after` names holds gated calls the same way.
  """

  alias Wardrik.Policy.AppRule
  alias Wardrik.Policy.Budget
  alias Wardrik.Policy.Call
  alias Wardrik.Policy.Decision
  alias Wardrik.Policy.Default
  alias Wardrik.Policy.Judge
  alias Wardrik.Policy.Read
  alias Wardrik.Policy.Rules

  defstruct name: nil,
            rules: [],
            default: :allow,
            by_annotation: %{},
            budget: nil,
            judge: nil,
            app_rules: []

  @type t() :: %__MODULE__{
          name: String.t() | nil,
          rules: list(),
          default: effect(),
          by_annotation: %{String.t() => effect()},
          budget: Budget.t() | nil,
          judge: Judge.t() | nil,
          app_rules: [AppRule.t()]
        }
  @type effect() :: :allow | :ask | :deny
  @type decision() :: :allow | {:ask, String.t()} | {:deny, String.t()}

  @keys ~w(allow allow_after ask deny default budget judge app_rules)

  @doc """
  Builds a policy from a keyword list or map. See the module docs for the keys.

      Wardrik.Policy.new!([deny: ["shell/*"], budget: [usd: 5.00]], name: "acme")

  Raises `ArgumentError` if a rule, budget, judge or app rule can't be read.

  ## Options

    * `:name` - names the policy in each `Wardrik.Policy.Decision`.
    * `:timezone` - where the budget's days, weeks and months begin when the budget doesn't set
      `timezone`. Defaults to `"Etc/UTC"`.
  """
  @spec new!(keyword() | map(), keyword()) :: t()
  def new!(fields, opts \\ []) do
    fields =
      fields
      |> strings()
      |> Map.replace_lazy("budget", &budget/1)
      |> Map.replace_lazy("judge", &judge/1)
      |> Map.replace_lazy("app_rules", &app_rules/1)

    case decode(fields, opts) do
      {:ok, policy} -> policy
      {:error, message} -> raise ArgumentError, message
    end
  end

  @doc """
  Reads a policy from a map with string keys, such as parsed YAML. Takes `new!/2`'s options.

  Returns `{:error, message}` for an unknown key or a rule that can't be parsed.
  """
  @spec decode(map(), keyword()) :: {:ok, t()} | {:error, String.t()}
  def decode(fields, opts \\ [])

  def decode(fields, opts) when is_map(fields) do
    opts = Keyword.validate!(opts, [:name, timezone: "Etc/UTC"])

    with :ok <- Read.check_known(fields, @keys, "a policy"),
         {:ok, rules} <- Rules.decode(fields),
         {:ok, {default, by_annotation}} <-
           fields
           |> Map.get("default", :allow)
           |> Default.decode(),
         {:ok, budget} <- decode_budget(fields["budget"], opts[:timezone]),
         {:ok, judge} <- handle_decode(Judge, fields["judge"]),
         {:ok, app_rules} <- decode_app_rules(fields["app_rules"]) do
      {:ok,
       %__MODULE__{
         name: opts[:name],
         rules: rules,
         default: default,
         by_annotation: by_annotation,
         budget: budget,
         judge: judge,
         app_rules: app_rules
       }}
    end
  end

  def decode(_fields, _opts), do: {:error, "a policy is a map of allow, ask, deny and default"}

  @doc "Encodes a policy as the map `decode/2` reads, without its `:name`."
  @spec to_json(t()) :: map()
  def to_json(%__MODULE__{} = policy) do
    %{
      "default" => Default.to_json(policy),
      "budget" => policy.budget && Budget.to_json(policy.budget),
      "judge" => policy.judge && Judge.to_json(policy.judge),
      "app_rules" => AppRule.to_json(policy.app_rules)
    }
    |> Map.merge(Rules.to_json(policy.rules))
    |> Read.present()
  end

  @doc """
  Decides a call to the tool `name`. Returns `:allow`, `{:ask, prompt}` or `{:deny, message}`.

  Given a list of policies, the strictest decision wins.

  ## Options

    * `:arguments` - the call's arguments, with string keys. `%{}` by default.
    * `:resources` - what the call acts on, such as file paths. `[]` by default.
    * `:annotations` - the tool's annotations, as `%{read_only: true}`. `%{}` by default.
    * `:labels` - labels for what the run has read, as `["outside"]`. `[]` by default.
    * `:evaluate` - asks a judge's model. See `t:Wardrik.Policy.Judge.evaluate/0`.
    * `:origin` - where the call comes from, as a `Wardrik.Policy.Origin`. Without it, app rules
      aren't asked.
  """
  @spec decide(t() | [t()], String.t(), keyword()) :: decision()
  def decide(policies, name, opts \\ []) do
    policies
    |> explain(name, opts)
    |> Decision.outcome()
  end

  @doc "Decides a call like `decide/3`, and returns a `Wardrik.Policy.Decision` that says what decided."
  @spec explain(t() | [t()], String.t(), keyword()) :: Decision.t()
  def explain(policies, name, opts \\ []) do
    opts =
      Keyword.validate!(opts,
        arguments: %{},
        resources: [],
        annotations: %{},
        labels: [],
        evaluate: nil,
        origin: nil
      )

    call = Call.new(name, opts)

    policies
    |> List.wrap()
    |> Enum.map(&verdict(&1, call))
    |> Decision.strictest()
  end

  @doc """
  Decides recorded tool calls again with `policies`, and returns the calls whose decision would change.

      {decisions, _cursor} = Wardrik.EventLog.view(MyApp.Events, "agt_1", Wardrik.DecisionLog)
      edited = Wardrik.Policy.new!([ask: ["shell/*"]], name: "coding")

      replay = Wardrik.Policy.replay([edited], decisions.calls)
      replay.changed
      #=> [%Wardrik.Policy.Replay.Change{record: %Wardrik.Policy.Record{...}, decision: ...}]

  Each call is decided the same way as a live call, with the data the log recorded for it: the
  arguments, resources and annotations, the labels of content the agent had read, and the judge's
  answers.

    * The judge's model is never called. If a policy adds or rewords a judge question, the log has
      no answer to it, and the calls that need the answer are returned in `:unanswered`. A call
      that a rule denies doesn't need the judge, so it's decided.
    * Budgets aren't replayed, because they depend on how much was spent at the time.
    * When the log shortened a call's arguments, the call has `truncated: true`. A rule that checks
      a long text argument may then decide differently than it would with the full arguments.
  """
  @spec replay(t() | [t()], [Wardrik.Policy.Record.t()]) :: Wardrik.Policy.Replay.t()
  def replay(policies, records) do
    policies
    |> List.wrap()
    |> Wardrik.Policy.Replay.build(records)
  end

  defp verdict(policy, call) do
    %{policy | default: Default.for_tool(policy, call)}
    |> Rules.decide(call)
    |> AppRule.weigh(policy.app_rules, call)
    |> Judge.weigh(policy.judge, call)
  end

  defp decode_app_rules(nil), do: {:ok, []}
  defp decode_app_rules(rules), do: AppRule.decode(rules)

  @doc """
  Returns `policy` with each of its app rules answered by `via`, a module that implements
  `Wardrik.Policy.AppRule` and its options.
  """
  @spec answer_app_rules(t(), {module(), keyword()}) :: t()
  def answer_app_rules(%__MODULE__{app_rules: rules} = policy, via),
    do: %{policy | app_rules: Enum.map(rules, &AppRule.answer_with(&1, via))}

  defp handle_decode(_module, nil), do: {:ok, nil}
  defp handle_decode(module, fields), do: module.decode(fields)

  defp decode_budget(nil, _timezone), do: {:ok, nil}
  defp decode_budget(fields, timezone), do: Budget.decode(fields, timezone: timezone)

  defp budget(budget) do
    budget
    |> strings()
    |> Map.new(fn
      {key, value} when key in ["per", "on_exhausted"] and is_atom(value) and value != nil ->
        {key, Atom.to_string(value)}

      {key, value} when key in ["grant", "price"] ->
        {key, strings(value)}

      field ->
        field
    end)
  end

  defp judge(judge) do
    case strings(judge) do
      %{"questions" => questions} = judge when is_list(questions) ->
        %{judge | "questions" => Enum.map(questions, &strings/1)}

      judge ->
        judge
    end
  end

  defp app_rules(rules) do
    rules
    |> strings()
    |> Map.new(fn {name, fields} -> {name, app_rule(fields)} end)
  end

  defp app_rule(fields) do
    fields
    |> strings()
    |> Map.replace_lazy("on_failure", &to_string/1)
  end

  defp strings(fields) do
    if (is_map(fields) and not is_struct(fields)) or Keyword.keyword?(fields),
      do: Map.new(fields, fn {key, value} -> {to_string(key), value} end),
      else: fields
  end
end
