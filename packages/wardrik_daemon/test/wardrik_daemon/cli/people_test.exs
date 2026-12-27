defmodule WardrikDaemon.CLI.PeopleTest do
  use WardrikDaemon.CLICase, async: true

  setup :start_daemon

  test "exports a person's data to a file, and erases it", context do
    assert {0, _output} =
             wardrik(context, ~w(knowledge put notes.md --user ana), "Ana likes tea.\n")

    assert {0, _output} =
             wardrik(context, ~w(knowledge put places.md --user ana), "Ana lives in Lyon.\n")

    path = Path.join(context.root, "ana.ndjson")

    assert {0, output} = wardrik(context, ["person", "export", "acme/@ana", "-o", path])
    assert output =~ "Saved everything the deployment holds about acme/@ana to #{path}."

    lines =
      path
      |> File.read!()
      |> String.split("\n", trim: true)
      |> Enum.map(&JSON.decode!/1)

    assert [%{"person" => "acme/@ana"} | _rest] = lines

    assert %{"type" => "knowledge", "path" => "notes.md", "content" => "Ana likes tea.\n"} in lines

    assert List.last(lines) == %{"end" => true}
    refute File.exists?(path <> ".partial")

    assert {0, output} = wardrik(context, ~w(person erase acme/@ana))
    assert output =~ "Erased acme/@ana: 2 knowledge files."

    assert {0, "Erased acme/@ana: nothing was left.\n"} =
             wardrik(context, ~w(person erase acme/@ana))

    assert {0, output} = wardrik(context, ~w(person export acme/@ana))
    refute output =~ "Ana likes tea."
    assert output =~ ~s({"end":true})

    assert failing(context, ~w(person erase acme)) =~ "acme isn't a person"
  end
end
