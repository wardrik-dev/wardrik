# reach:disable-for-this-file behaviour_candidate -- park reasons share Wardrik.Format's callbacks
defmodule Wardrik.Tool.Challenge do
  @moduledoc ~S"""
  A tool's own request that a person type a phrase to confirm its call before the call carries on.

  `Wardrik.Tool.Confirmation` asks for a yes instead of a phrase.
  [Approvals](https://hexdocs.pm/wardrik/approvals.html) shows how a person answers a call that
  waits.

      run: fn %{"list_id" => id}, context ->
        if Wardrik.Tool.Challenge.confirmed?(context),
          do: MyApp.Lists.delete(id),
          else: {:park, Wardrik.Tool.Challenge.new("Delete the list #{id}?", "DELETE")}
      end

  The call waits for a person's approval, and the person sees the `message` on the approval card
  that `Wardrik.Tool.Confirmation` uses. The card also asks the person to type the `phrase`. An
  approval that doesn't give the phrase is refused before it reaches the agent, so every place
  that approves calls asks for it.

  Use it where one click is too easy, such as for a call that deletes data nobody can restore.
  The phrase slows a person down. It doesn't prove that a person typed it, because anyone who
  holds a token that may approve the call can send the phrase.
  """

  @behaviour Wardrik.Format

  alias Wardrik.Context
  alias Wardrik.Tool.Answer
  alias Wardrik.ToolCall

  @enforce_keys [:message, :phrase]
  defstruct [:message, :phrase, interrupt: "tool_challenge", labels: []]

  @type t() :: %__MODULE__{
          message: String.t(),
          phrase: String.t(),
          interrupt: String.t(),
          labels: [String.t()]
        }

  @doc """
  Returns a request that a person type `phrase` to confirm the call, showing them `message`.

    * `:labels` - the labels of what the run had read, which the person sees beside the message.
  """
  @spec new(String.t(), String.t(), labels: [String.t()]) :: t()
  def new(message, phrase, opts \\ []),
    do: %__MODULE__{message: message, phrase: phrase, labels: Keyword.get(opts, :labels, [])}

  @doc "Returns `true` when a person approved this tool call's challenge."
  @spec confirmed?(Context.t()) :: boolean()
  def confirmed?(%Context{} = context), do: Answer.approve?(context, __MODULE__)

  @doc false
  @spec check(Context.t(), ToolCall.t()) :: :run | {:error, String.t()} | {:park, t()}
  def check(%Context{} = context, call), do: Answer.check(context, call, __MODULE__)

  @impl Wardrik.Format
  def type, do: "tool_challenge"

  @impl Wardrik.Format
  def version, do: 1

  @impl Wardrik.Format
  def dump(%__MODULE__{} = challenge),
    do: %{
      "message" => challenge.message,
      "phrase" => challenge.phrase,
      "labels" => challenge.labels
    }

  @impl Wardrik.Format
  def load(1, %{"message" => message, "phrase" => phrase, "labels" => labels}),
    do: {:ok, new(message, phrase, labels: labels)}
end
