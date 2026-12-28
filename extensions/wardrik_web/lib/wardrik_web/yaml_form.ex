defmodule WardrikWeb.YamlForm do
  @moduledoc """
  The YAML editor's form, which the Policies and Workflows pages use.

  The page keeps the text in `yaml` and what it reads as in `edited`, which is `nil` while the
  text doesn't read. `problem` holds what the last check found. The page's `YamlEditor` hook
  marks the line and column of a YAML error when the page sends `"yaml-problem"`.
  """

  import Phoenix.Component, only: [assign: 2, assign: 3]
  import Phoenix.LiveView, only: [push_event: 3]

  @doc """
  Writes a map as YAML, with the keys in `order` first and the others after them by name.
  """
  @spec write(map(), [String.t()]) :: String.t()
  def write(fields, order) do
    known = Enum.filter(order, &Map.has_key?(fields, &1))
    other = Enum.sort(Map.keys(fields) -- order)

    (known ++ other)
    |> Enum.map_join(&Ymlr.document!(%{&1 => fields[&1]}))
    |> String.replace("---\n", "")
  end

  @doc """
  Takes the YAML, the name and the owner that the page's form sent in `params`, then checks
  the YAML with `check`. The form sends no owner while it has no "Save for" menu, and the page
  keeps the owner it has.
  """
  @spec change(Phoenix.LiveView.Socket.t(), map(), (Phoenix.LiveView.Socket.t() ->
                                                      Phoenix.LiveView.Socket.t())) ::
          Phoenix.LiveView.Socket.t()
  def change(socket, %{"yaml" => yaml, "name" => name} = params, check) do
    socket
    |> assign(yaml: yaml, name: String.trim(name))
    |> assign(:owner, Map.get(params, "owner", socket.assigns.owner))
    |> check.()
  end

  @doc """
  Reads the socket's `yaml` and checks it.

  Text that doesn't read as YAML, or reads as something other than a map, sets `problem`, and
  `shape` is the problem for a value that isn't a map. Otherwise `ask` checks the map with the
  page's check operation and returns the socket with `problem` set.
  """
  @spec check(
          Phoenix.LiveView.Socket.t(),
          (Phoenix.LiveView.Socket.t(), map() -> Phoenix.LiveView.Socket.t()),
          String.t()
        ) :: Phoenix.LiveView.Socket.t()
  def check(%{assigns: %{yaml: yaml}} = socket, ask, shape) do
    case read(yaml, shape) do
      {:ok, fields} ->
        socket
        |> mark(%{})
        |> assign(:edited, fields)
        |> ask.(fields)

      {:error, problem, at} ->
        socket
        |> mark(at)
        |> assign(edited: nil, problem: problem)
    end
  end

  defp read(yaml, shape) do
    case YamlElixir.read_from_string(yaml) do
      {:ok, fields} when is_map(fields) ->
        {:ok, fields}

      {:ok, nil} ->
        {:ok, %{}}

      {:ok, _other} ->
        {:error, shape, %{}}

      {:error, %{line: line, column: column}} when is_integer(line) ->
        {:error,
         "This isn't valid YAML at line #{line}, column #{column}. Check the indentation and brackets.",
         %{line: line, column: column}}

      {:error, _error} ->
        {:error, "This isn't valid YAML. Check the indentation and brackets.", %{}}
    end
  end

  defp mark(socket, at), do: push_event(socket, "yaml-problem", at)

  @doc "Says where a saved item comes from: `config` for the configuration's, `saved` otherwise."
  @spec name_source(map()) :: String.t()
  def name_source(%{"source" => "config"}), do: "config"
  def name_source(_saved), do: "saved"

  @doc "Labels the Save button: `Save` for a saved item under its own name, `Save as NAME` otherwise."
  @spec say_save(map() | nil, String.t()) :: String.t()
  def say_save(%{"source" => "runtime", "name" => name}, name), do: "Save"
  def say_save(_item, name), do: "Save as #{name}"
end
