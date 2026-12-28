defmodule WardrikWeb.SectionCard do
  @moduledoc """
  A card whose tables are grouped into sections that a person can fold.

      import WardrikWeb.SectionCard

      <.section_card id="activity" title="Since you were away">
        <:facts><b>20 runs</b></:facts>
        <.section id="activity-runs" label="Latest runs" count={20} open>
          <.section_table id="runs" rows={@runs}>
            <:col :let={run} label="Agent">
              <.link navigate={run.path} class="section-name">{run.agent}</.link>
              <small>{run.project}</small>
            </:col>
            <:col :let={run} label="Spent" numeric>{run.cost}</:col>
          </.section_table>
          <:more navigate="/runs">All runs</:more>
        </.section>
      </.section_card>

  The browser remembers which sections the person opened or folded, by each section's ID. The
  dashboard's script does this. A page of your own app that shows the card needs to handle the
  `wardrik:fold` event, which each section sends as the section appears.

  `priv/static/section_card.css` styles the card. The dashboard's styles include the file. An app
  that shows the card on its own pages imports the file, and sets the custom properties that the
  file reads: `--ink`, `--muted`, `--line`, `--bg-raised`, `--bg-sunk`, `--accent`, `--accent-ink`,
  `--bad`, `--mono` and `--radius`.

  These classes style what is in a cell: `section-name` for the name of the row's item,
  `section-text` for text that is cut after two lines, and a `small` element for a second line.
  """

  use Phoenix.Component

  alias Phoenix.LiveView.JS

  @doc "The card around the sections, with an optional title and a few facts beside the title."
  attr :id, :string, required: true
  attr :title, :string, default: nil
  attr :class, :any, default: nil
  slot :facts, doc: "What sums up the sections, at the right of the title."
  slot :inner_block, required: true

  @spec section_card(map()) :: Phoenix.LiveView.Rendered.t()
  def section_card(assigns) do
    ~H"""
    <section id={@id} class={["section-card", @class]} aria-label={@title}>
      <header :if={@title} class="section-head">
        <h2>{@title}</h2>
        <p :if={@facts != []}>{render_slot(@facts)}</p>
      </header>
      {render_slot(@inner_block)}
    </section>
    """
  end

  @doc "A section that folds to one line: its label, how many items it has, and a few words."
  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :count, :integer, required: true
  attr :tone, :string, default: nil, values: [nil, "needs", "bad"], doc: "Colors the count."
  attr :about, :string, default: nil, doc: "What the section's line always says at its right."
  attr :note, :string, default: nil, doc: "What the section's line says while it's folded."
  attr :open, :boolean, default: false, doc: "Whether it's open until the person folds it."
  slot :inner_block, required: true

  slot :more, doc: "The link to the page that lists everything." do
    attr :navigate, :string
    attr :patch, :string
  end

  @spec section(map()) :: Phoenix.LiveView.Rendered.t()
  def section(assigns) do
    ~H"""
    <details id={@id} class="section-fold" data-remember open={@open} phx-mounted={restore_fold()}>
      <summary>
        <span class="section-label">{@label}</span>
        <span class={["section-count", @tone]}>{@count}</span>
        <span :if={@about} class="section-about">{@about}</span>
        <span :if={@note} class="section-note">{@note}</span>
      </summary>
      {render_slot(@inner_block)}
      <.link
        :for={more <- @more}
        class="section-more"
        {Map.take(more, [:navigate, :patch])}
      >
        {render_slot(more)}
      </.link>
    </details>
    """
  end

  defp restore_fold do
    "open"
    |> JS.ignore_attributes()
    |> JS.dispatch("wardrik:fold")
  end

  @doc """
  A section's table. On a phone each row is a block: the first column on top, then each other
  column's label and value.
  """
  attr :id, :string, required: true
  attr :rows, :list, required: true
  attr :row_id, :any, default: nil, doc: "Returns a row's ID, given the row."
  attr :even, :boolean, default: false, doc: "Gives columns the same widths in every section."

  slot :col, required: true do
    attr :label, :string, required: true
    attr :numeric, :boolean, doc: "Aligns the column at its right."
    attr :title, :any, doc: "Returns what a cell says on hover, given the row."
  end

  slot :action, doc: "The buttons at the end of each row."

  @spec section_table(map()) :: Phoenix.LiveView.Rendered.t()
  def section_table(assigns) do
    ~H"""
    <div class="section-scroll">
      <table class={["section-table", @even && "even"]}>
        <thead>
          <tr>
            <th :for={col <- @col} class={col[:numeric] && "num"}>{col.label}</th>
            <th :if={@action != []} class="section-actions" aria-label="Actions"></th>
          </tr>
        </thead>
        <tbody id={@id}>
          <tr :for={row <- @rows} id={@row_id && @row_id.(row)}>
            <td
              :for={col <- @col}
              data-label={col.label}
              class={col[:numeric] && "num"}
              title={col[:title] && col.title.(row)}
            >
              {render_slot(col, row)}
            </td>
            <td :if={@action != []} class="section-actions">
              <div>{render_slot(@action, row)}</div>
            </td>
          </tr>
        </tbody>
      </table>
    </div>
    """
  end

  @doc "What a section with nothing to list says."
  slot :inner_block, required: true

  @spec section_empty(map()) :: Phoenix.LiveView.Rendered.t()
  def section_empty(assigns) do
    ~H"""
    <p class="section-empty">{render_slot(@inner_block)}</p>
    """
  end
end
