defmodule Wardrik.Workflow.SendBack do
  @moduledoc """
  Sends a job's work back to an earlier job when the job finds it isn't done.

  It's the `send-back` key of a `Wardrik.Workflow.Job`. [Run workflows](workflows.md) introduces
  jobs.

      review:
        needs: code
        steps:
          - id: review
            agent: reviewer
            prompt: Review ${{ needs.code.outputs.branch }}.
            outputs:
              verdict: {type: string, enum: [approve, changes]}
              notes: {type: string}
        send-back:
          to: code
          if: ${{ steps.review.outputs.verdict == 'changes' }}
          feedback: ${{ steps.review.outputs.notes }}
          max-iterations: 3

    * `to` - the job to run again. It must be one that this job needs, directly or through others.
    * `if` - read after the job's steps. When it's true, `to` runs again, and so does every job
      after it, this one included.
    * `feedback` - what `to` reads in `sent_back.feedback` when it runs again.
    * `max-iterations` - the most times `to` may run, its first time included. When this job would
      send work back once more, it fails instead. Defaults to `3`.

  A job that the send-back runs again while it's running, such as one that runs beside this one,
  is stopped where it is and starts again. A rerun of the run from this job, or from one before
  it, counts iterations from `1` again.

  While a job runs again, `sent_back` holds `from` (the job that sent the work back), `feedback`
  and `iteration` (`2` the first time it runs again). It's `null` the first time.
  """

  alias Wardrik.Expression
  alias Wardrik.Expression.Template
  alias Wardrik.Workflow.Fields

  @enforce_keys [:to, :if, :feedback, :max_iterations]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{
          to: String.t(),
          if: Expression.t(),
          feedback: Template.t() | nil,
          max_iterations: pos_integer()
        }

  @keys ["to", "if", "feedback", "max-iterations"]

  @doc """
  Reads a job's `send-back`.

  ## Options

    * `:contexts` - the contexts its expressions may name.
    * `:at` - where it is, for messages, such as `jobs.review.send-back`.
  """
  @spec decode(term(), contexts: [String.t()], at: String.t()) ::
          {:ok, t()} | {:error, String.t()}
  def decode(fields, opts) when is_map(fields) do
    contexts = Keyword.fetch!(opts, :contexts)
    where = Keyword.fetch!(opts, :at)

    with :ok <- Fields.check_keys(fields, @keys, where),
         {:ok, to} <- fetch_to(fields, where),
         {:ok, condition} <- Fields.fetch_expression(fields, "if", contexts, where, "true"),
         {:ok, feedback} <- Fields.fetch_template(fields, "feedback", contexts, where),
         {:ok, most} <- fetch_max_iterations(fields, where) do
      {:ok, %__MODULE__{to: to, if: condition, feedback: feedback, max_iterations: most}}
    end
  end

  def decode(_fields, opts), do: {:error, "#{opts[:at]} is a map with to and if"}

  defp fetch_to(%{"to" => to}, where), do: Fields.check_name(to, "#{where}.to")
  defp fetch_to(_fields, where), do: {:error, "#{where} needs to, the job to send work back to"}

  defp fetch_max_iterations(fields, where) do
    case Map.get(fields, "max-iterations", 3) do
      most when is_integer(most) and most > 1 -> {:ok, most}
      _other -> {:error, "#{where}: max-iterations is a whole number above 1"}
    end
  end
end
