defmodule WardrikDaemon.Packs.Local do
  @moduledoc """
  Checks that the daemon's running configuration holds a pack's `local` settings, the ones only
  `config.yaml` can hold. `wardrik pack install` adds them to `config.yaml` and restarts the
  daemon before it installs the pack.

      ["roles.ops-observer"] =
        WardrikDaemon.Packs.Local.list_missing(
          %{"roles" => %{"ops-observer" => %{"rules" => []}}},
          config
        )

  Each setting counts as present when `config.yaml` has an entry of the same name, whatever the
  entry holds:

    * `harnesses` - each harness, by name.
    * `checkouts` - each checkout, by name.
    * `roles` - each role, by name.
    * `bindings` - each binding: a binding with the same `org` and `role` that names every one of
      its `subjects`.
    * `workspace` - each agent in `shared`, written `agent:NAME`.

  A key it doesn't know is reported as missing, so a setting it can't check is never passed over.
  """

  alias WardrikDaemon.Config

  @doc """
  Returns the path in `config.yaml` of each of `local`'s settings that `config` doesn't hold,
  such as `harnesses.claude`.
  """
  @spec list_missing(map(), Config.t()) :: [String.t()]
  def list_missing(local, %Config{} = config) do
    local
    |> Enum.sort()
    |> Enum.flat_map(fn {key, entry} -> check(key, entry, config) end)
  end

  defp check("harnesses", names, config) do
    declared = list_declared(config.harnesses)
    list_absent(names, "harnesses", declared)
  end

  defp check("checkouts", checkouts, config) do
    declared = list_declared(config.checkouts)

    checkouts
    |> Map.keys()
    |> list_absent("checkouts", declared)
  end

  defp check("roles", roles, config) do
    declared = Map.keys(config.access.roles)

    roles
    |> Map.keys()
    |> list_absent("roles", declared)
  end

  defp check("bindings", bindings, config) do
    for binding <- bindings,
        not Enum.any?(config.access.bindings, &covers?(&1, binding)),
        do: describe_binding(binding)
  end

  defp check("workspace", workspace, config) do
    shared =
      config.workspace
      |> Keyword.get(:shared, %{})
      |> Map.keys()
      |> Enum.map(&("agent:" <> &1))

    workspace
    |> Map.get("shared", %{})
    |> Map.keys()
    |> list_absent("workspace.shared", shared)
  end

  defp check(key, _entry, _config), do: [key]

  defp list_declared(section), do: Enum.map(section, fn {name, _opts} -> to_string(name) end)

  defp list_absent(names, path, declared) do
    for name <- Enum.sort(names), name not in declared, do: "#{path}.#{name}"
  end

  defp covers?(declared, %{"org" => org, "role" => role, "subjects" => subjects}),
    do: declared.org == org and declared.role == role and subjects -- declared.subjects == []

  defp covers?(_declared, _binding), do: false

  defp describe_binding(binding) do
    subjects =
      binding
      |> Map.get("subjects", [])
      |> Enum.join(", ")

    "bindings.#{binding["role"]} (#{binding["org"]}: #{subjects})"
  end
end
