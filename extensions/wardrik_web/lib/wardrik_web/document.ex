defmodule WardrikWeb.Document do
  @moduledoc """
  Shows a file as a document. A Markdown file is rendered, and any other file shows its text.

    * Raw HTML and unsafe links in Markdown are dropped.
    * YAML frontmatter shows as a block above the text.
    * A link to another file, such as `notes/launch.md`, opens that file on the dashboard.
  """
  use Phoenix.Component

  import WardrikWeb.Components, only: [code: 1]

  @sanitize Keyword.merge(MDEx.Document.default_sanitize_options(),
              add_tags: ["input"],
              add_tag_attributes: %{"input" => ["checked", "disabled"]},
              add_tag_attribute_values: %{"input" => %{"type" => ["checkbox"]}}
            )

  @markdown [
    extension: [strikethrough: true, table: true, autolink: true, tasklist: true],
    sanitize: @sanitize
  ]

  @languages %{".json" => "json", ".yaml" => "yaml", ".yml" => "yaml"}

  attr :path, :string, required: true
  attr :content, :string, required: true
  attr :link, :any, required: true, doc: "takes a file's path, and returns the URL that opens it"

  @doc "Renders the file at `path`."
  @spec document(map()) :: Phoenix.LiveView.Rendered.t()
  def document(assigns) do
    extension = Path.extname(assigns.path)

    cond do
      String.trim(assigns.content) == "" -> empty(assigns)
      extension in [".md", ".markdown"] -> markdown(assigns)
      language = @languages[extension] -> color(assign(assigns, :language, language))
      true -> plain(assigns)
    end
  end

  defp empty(assigns), do: ~H|<p class="sub">This file is empty.</p>|
  defp color(assigns), do: ~H|<.code text={@content} language={@language} />|
  defp plain(assigns), do: ~H|<pre class="plain-text">{@content}</pre>|

  defp markdown(assigns) do
    {front, body} = split(assigns.content)
    assigns = assign(assigns, front: front, html: render_html(body, assigns))

    ~H"""
    <.code :if={@front} text={@front} language="yaml" />
    <div class="md document">{Phoenix.HTML.raw(@html)}</div>
    """
  end

  defp split(content) do
    case Regex.run(~r/\A---[ \t]*\r?\n(.*?)\r?\n---[ \t]*(?:\r?\n|\z)(.*)\z/s, content) do
      [_all, front, body] -> {front, body}
      nil -> {nil, content}
    end
  end

  defp render_html(body, %{path: path, link: link}) do
    body
    |> MDEx.parse_document!(@markdown)
    |> MDEx.traverse_and_update(&point(&1, Path.dirname(path), link))
    |> MDEx.to_html!(@markdown)
  end

  defp point(%MDEx.Link{url: url} = node, folder, link) do
    case URI.new(url) do
      {:ok, %URI{scheme: nil, host: nil, path: "/" <> _rest}} ->
        node

      {:ok, %URI{scheme: nil, host: nil, path: path}} when path not in [nil, ""] ->
        open(node, folder, path, link)

      _elsewhere ->
        node
    end
  end

  defp point(node, _folder, _link), do: node

  defp open(node, folder, path, link) do
    target =
      path
      |> URI.decode()
      |> Path.expand("/" <> folder)
      |> String.trim_leading("/")

    %{node | url: link.(target)}
  end
end
