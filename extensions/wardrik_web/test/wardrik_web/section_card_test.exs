defmodule WardrikWeb.SectionCardTest do
  use ExUnit.Case, async: true

  import Phoenix.Component
  import Phoenix.LiveViewTest
  import WardrikWeb.SectionCard

  defp render_card(rows, open) do
    assigns = %{rows: rows, open: open}

    ~H"""
    <.section_card id="card" title="Since you were away">
      <:facts><b>2 runs</b></:facts>
      <.section id="runs" label="Latest runs" count={2} tone="needs" note="triage" open={@open}>
        <.section_table id="run-rows" rows={@rows} row_id={&"run-#{&1.id}"}>
          <:col :let={run} label="Agent" title={& &1.id}>{run.agent}</:col>
          <:col :let={run} label="Spent" numeric>{run.cost}</:col>
          <:action :let={run}><button>Stop {run.agent}</button></:action>
        </.section_table>
        <:more navigate="/runs">All runs</:more>
      </.section>
    </.section_card>
    """
    |> rendered_to_string()
    |> LazyHTML.from_fragment()
  end

  defp read_text(page, selector) do
    page
    |> LazyHTML.query(selector)
    |> LazyHTML.text()
    |> String.trim()
  end

  test "a section says its label, count and note, and lists its rows" do
    page = render_card([%{id: "r1", agent: "triage", cost: "$0.10"}], true)

    assert read_text(page, "#card h2") == "Since you were away"
    assert read_text(page, "#card header p") == "2 runs"
    assert read_text(page, "#runs[open] .section-count.needs") == "2"
    assert read_text(page, "#runs .section-note") == "triage"
    assert read_text(page, "#run-r1 td[data-label=Agent][title=r1]") == "triage"
    assert read_text(page, "#run-r1 td.num[data-label=Spent]") == "$0.10"
    assert read_text(page, "#run-r1 .section-actions button") == "Stop triage"
    assert read_text(page, "#runs a.section-more[href='/runs']") == "All runs"
  end

  test "a section starts folded unless it's open, and the browser remembers a change" do
    page = render_card([], false)

    folded = LazyHTML.query(page, "details#runs[data-remember]:not([open])")
    assert [mounted] = LazyHTML.attribute(folded, "phx-mounted")
    assert mounted =~ "wardrik:fold"
  end
end
