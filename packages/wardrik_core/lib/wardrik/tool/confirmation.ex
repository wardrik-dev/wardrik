# reach:disable-for-this-file behaviour_candidate -- park reasons share Wardrik.Format's callbacks
defmodule Wardrik.Tool.Confirmation do
  @moduledoc ~S"""
  A tool's own request that a person confirm its call before the call carries on.

  Use it when the tool itself knows that a call is risky. To make calls wait by a rule, without
  changing the tool, use a policy. [Approvals](https://hexdocs.pm/wardrik/approvals.html) shows
  how a person answers a call that waits.

      run: fn %{"order_id" => id, "amount" => amount}, context ->
        if amount > 500 and not Wardrik.Tool.Confirmation.confirmed?(context),
          do: {:park, Wardrik.Tool.Confirmation.new("Refund $#{amount} on #{id}?")},
          else: MyApp.Refunds.create(id, amount)
      end

  The call waits for a person. The person sees the `message` on the approval card that a policy's
  ask also uses.

    1. If the person approves, the tool runs the call again, with the same call ID, and
       `confirmed?/1` returns `true` for that run.
    2. If the person denies, the call fails with the person's reason, and the tool doesn't run.

  Code that a tool runs before it asks runs again on the confirmed run, so a tool asks before it
  changes anything. A policy still decides first. A tool can ask where a policy allows, but it
  can't skip a policy's ask or denial.

  To have the person type a phrase before they approve, use `Wardrik.Tool.Challenge`.
  """

  @behaviour Wardrik.Format

  alias Wardrik.Context
  alias Wardrik.Tool.Answer
  alias Wardrik.ToolCall

  @enforce_keys [:message]
  defstruct [:message, interrupt: "tool_approval", labels: []]

  @type t() :: %__MODULE__{message: String.t(), interrupt: String.t(), labels: [String.t()]}

  @doc """
  Returns a request that a person confirm the call, showing them `message`.

    * `:labels` - the labels of what the run had read, which the person sees beside the message.
  """
  @spec new(String.t(), labels: [String.t()]) :: t()
  def new(message, opts \\ []),
    do: %__MODULE__{message: message, labels: Keyword.get(opts, :labels, [])}

  @doc "Returns `true` when a person approved this tool call's confirmation."
  @spec confirmed?(Context.t()) :: boolean()
  def confirmed?(%Context{} = context), do: Answer.approve?(context, __MODULE__)

  @doc false
  @spec check(Context.t(), ToolCall.t()) :: :run | {:error, String.t()} | {:park, t()}
  def check(%Context{} = context, call), do: Answer.check(context, call, __MODULE__)

  @impl Wardrik.Format
  def type, do: "tool_confirmation"

  @impl Wardrik.Format
  def version, do: 1

  @impl Wardrik.Format
  def dump(%__MODULE__{} = confirmation),
    do: %{"message" => confirmation.message, "labels" => confirmation.labels}

  @impl Wardrik.Format
  def load(1, %{"message" => message, "labels" => labels}),
    do: {:ok, new(message, labels: labels)}
end
