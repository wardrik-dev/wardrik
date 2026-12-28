defmodule WardrikWeb.Owners do
  @moduledoc false

  alias WardrikWeb.OwnerSection

  @doc """
  Lists every owner's items with `list`, which lists one owner's items, as one section for each
  owner: the signed-in person first, then the orgs, then the whole deployment. Returns the
  sections, and a sentence for each owner whose items couldn't be listed, such as
  "Acme: Not yours.". That owner has no section. With no owners, the page's items have no owner,
  and `list` gets `nil`.

  `names` maps an org to the name that the page shows for it, such as `%{"default" => "Acme"}`.
  An org without a name shows its ID.
  """
  @spec group([String.t() | nil], (String.t() | nil -> {:ok, list()} | {:error, term()}),
          person: String.t() | nil,
          names: %{String.t() => String.t()}
        ) :: {[OwnerSection.t()], [String.t()]}
  def group([], list, opts), do: group([nil], list, opts)

  def group(owners, list, opts) do
    person = Keyword.get(opts, :person)
    names = Keyword.get(opts, :names, %{})

    owners
    |> Enum.sort_by(&rank(&1, person))
    |> Enum.map(&{&1, list.(&1)})
    |> Enum.split_with(&match?({_owner, {:ok, _items}}, &1))
    |> then(fn {listed, failed} ->
      {Enum.map(listed, &describe_listed(&1, person, names)),
       Enum.map(failed, &describe_failed(&1, person, names))}
    end)
  end

  defp describe_listed({owner, {:ok, items}}, person, names),
    do: describe(owner, person, names, items)

  defp describe_failed({owner, {:error, error}}, person, names),
    do: "#{name(owner, person, names)}: #{WardrikWeb.Components.message(error)}"

  @doc "Returns the owner a page opens on: the signed-in person, or else the first owner."
  @spec choose_owner([String.t()], String.t() | nil) :: String.t() | nil
  def choose_owner(owners, person) do
    if person in owners, do: person, else: List.first(owners)
  end

  @doc "Returns each org's name, from the dashboard's `:owner_names` function."
  @spec read_names(WardrikWeb.Dashboard.t(), Wardrik.Scope.t()) :: %{String.t() => String.t()}
  def read_names(%WardrikWeb.Dashboard{owner_names: nil}, _scope), do: %{}

  def read_names(%WardrikWeb.Dashboard{owner_names: {module, function}}, scope),
    do: apply(module, function, [scope])

  @doc "Returns the items of `owner`'s section, or `[]` when `owner` has no section."
  @spec find_items([OwnerSection.t()], String.t() | nil) :: [map()]
  def find_items(sections, owner) do
    case Enum.find(sections, &(&1.owner == owner)) do
      nil -> []
      section -> section.items
    end
  end

  @doc ~s(Returns what the page calls `owner`: "Me", "Whole deployment", or the org's name.)
  @spec name(String.t() | nil, String.t() | nil, %{String.t() => String.t()}) :: String.t()
  def name(nil, _person, _names), do: ""
  def name("deployment", _person, _names), do: "Whole deployment"
  def name(person, person, _names), do: "Me"
  def name(org, _person, names), do: Map.get(names, org, org)

  @doc "Returns the section's name, or `page` for a section whose items have no owner."
  @spec label(OwnerSection.t(), String.t()) :: String.t()
  def label(%OwnerSection{owner: nil}, page), do: page
  def label(%OwnerSection{name: name}, _page), do: name

  @doc "Returns a word for `section` that page IDs can hold: `me`, `deployment`, or `org-` and the org."
  @spec name_id(OwnerSection.t()) :: String.t()
  def name_id(%OwnerSection{owner: nil}), do: "all"
  def name_id(%OwnerSection{owner: "deployment"}), do: "deployment"
  def name_id(%OwnerSection{name: "Me"}), do: "me"
  def name_id(%OwnerSection{owner: org}), do: "org-" <> org

  defp describe(nil, person, names, items), do: section(nil, person, names, "", items)

  defp describe("deployment" = owner, person, names, items),
    do: section(owner, person, names, "Every agent in this deployment", items)

  defp describe(person, person, names, items),
    do: section(person, person, names, "Only you", items)

  defp describe(org, person, names, items),
    do: section(org, person, names, "Everyone in #{name(org, person, names)}", items)

  defp section(owner, person, names, audience, items) do
    %OwnerSection{
      owner: owner,
      name: name(owner, person, names),
      audience: audience,
      items: items
    }
  end

  defp rank(person, person), do: 0
  defp rank("deployment", _person), do: 2
  defp rank(_org, _person), do: 1
end
