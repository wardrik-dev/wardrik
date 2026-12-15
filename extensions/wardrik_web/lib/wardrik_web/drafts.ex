defmodule WardrikWeb.Drafts do
  @moduledoc """
  The answers an agent is writing, as markdown, or what the agent is doing while it writes none.

  A page shows it under `WardrikWeb.Timeline.timeline/1`, with the ID `"drafts"`:

      <.live_component module={WardrikWeb.Drafts} id="drafts" chat={true} doing={@read["activity"]} />

    * `:chat` - whether to leave out the header. Defaults to `false`.
    * `:doing` - the agent's activity while a run goes, as `agent.read` gives it. Optional.

  `WardrikWeb.Timeline.add_draft/2` updates it. It's a LiveComponent so that new text updates only
  this element. An update to the page itself makes the browser walk every element of the timeline.
  """

  use Phoenix.LiveComponent

  alias WardrikWeb.Timeline

  @impl true
  def mount(socket), do: {:ok, assign(socket, drafts: %{}, chat: false, doing: nil)}

  @impl true
  def render(assigns) do
    ~H"""
    <div class={["timeline drafts", @chat && "chat"]} id="timeline-drafts" phx-hook="FollowEnd">
      <article :for={{id, text} <- @drafts} :key={id} class="msg" id={"draft-#{id}"}>
        <header :if={!@chat}><b>Generating…</b><span class="pill running">running</span></header>
        <div class="step">
          <Timeline.markdown
            :for={{block, index} <- split_blocks(text)}
            :key={index}
            text={block}
          />
        </div>
      </article>
      <.working :if={@doing && @drafts == %{}} doing={@doing} />
    </div>
    """
  end

  @doc """
  Splits markdown that is still being written into blocks, each with its index. Only the last block
  changes as text is added, so the page renders the others once.

  A block ends at a blank line, unless the line is in a fenced code block or the next line is
  indented or a list item.

      WardrikWeb.Drafts.split_blocks("One.\n\nTwo")
      #=> [{"One.\n\n", 0}, {"Two", 1}]
  """
  @spec split_blocks(String.t()) :: [{String.t(), non_neg_integer()}]
  def split_blocks(text) do
    ~r/^ {0,3}(`{3,}|~{3,}).*?(?:^ {0,3}\1[`~]*[ \t]*$|\z)|\n[ \t]*\n(?=[^\s*+\-\d])/ms
    |> Regex.scan(text, return: :index)
    |> Enum.flat_map(&list_block_end/1)
    |> cut_text(text)
    |> Enum.with_index()
  end

  defp list_block_end([{at, length}]), do: [at + length]
  defp list_block_end([_fence | _mark]), do: []

  defp cut_text(ends, text) do
    starts = [0 | ends]

    starts
    |> Enum.zip(ends ++ [byte_size(text)])
    |> Enum.map(fn {from, to} -> binary_part(text, from, to - from) end)
    |> Enum.reject(&(&1 == ""))
  end

  attr :doing, :map, required: true

  # A line saying what the agent does now, with how long it has been at it.
  defp working(assigns) do
    assigns = assign(assigns, :label, working_label(assigns.doing["doing"] || []))

    ~H"""
    <div class="working" role="status">
      <span class="dots" aria-hidden="true"><i></i><i></i><i></i></span>
      <span>{@label}</span>
      <span
        :if={@doing["since"]}
        class="sub"
        id="working-elapsed"
        phx-hook="Elapsed"
        phx-update="ignore"
        data-since={@doing["since"]}
      ></span>
    </div>
    """
  end

  @running ~w(wardrik.tool_call.started wardrik.tool_call.retrying)

  defp working_label(doing) do
    case Enum.filter(doing, &(&1["type"] in @running)) do
      [] -> step_label(List.last(doing))
      calls -> "Using " <> Enum.map_join(calls, ", ", &Timeline.tool_name(&1["tool"]["name"]))
    end
  end

  defp step_label(%{"type" => "wardrik.message.retrying"}), do: "Trying the model again"
  defp step_label(%{"type" => "wardrik.message.started"}), do: "Thinking"
  defp step_label(_step), do: "Working"
end
