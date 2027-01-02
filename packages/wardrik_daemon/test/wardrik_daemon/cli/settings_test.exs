defmodule WardrikDaemon.CLI.SettingsTest do
  use WardrikDaemon.CLICase, async: true

  @moduletag shutdown_timeout: 5_000

  setup :start_daemon

  defp write_settings(context, text) do
    path = Path.join(context.root, "settings.yaml")
    File.write!(path, text)
    path
  end

  test "saves the settings in a file, and shows them as a file that can be saved", context do
    assert {0, "{}\n"} = wardrik(context, ["config", "show"])

    ref = :telemetry_test.attach_event_handlers(self(), [[:wardrik_daemon, :started]])
    %{wardrik: wardrik} = context
    file = write_settings(context, "media: {url: https://media.acme.test/uploads}\n")
    assert {0, said} = wardrik(context, ["config", "save", file])
    assert said =~ "Saved the settings."

    assert_receive {[:wardrik_daemon, :started], ^ref, _measurements, %{wardrik: ^wardrik}},
                   20_000

    assert {0, shown} = wardrik(context, ["config", "show"])
    assert JSON.decode!(shown) == %{"media" => %{"url" => "https://media.acme.test/uploads"}}

    again = write_settings(context, shown)
    assert {0, _same} = wardrik(context, ["config", "save", again])

    assert {0, json} = wardrik(context, ["config", "show", "--json"])
    assert %{"saved" => %{"media" => _media}, "config" => _config} = JSON.decode!(json)
  end

  test "says why settings can't be saved", context do
    broken = write_settings(context, "- media\n")
    assert failing(context, ["config", "save", broken]) =~ "isn't settings"

    unknown = write_settings(context, "storage: {}\n")
    assert failing(context, ["config", "save", unknown]) =~ "storage"
  end
end
