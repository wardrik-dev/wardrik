defmodule WardrikDaemon.DumpTest do
  use WardrikDaemon.CLICase, async: true

  alias WardrikDaemon.Client
  alias WardrikDaemon.Dump
  alias WardrikDaemon.Tokens

  # A daemon of its own directories, whose store is on disk and not running.
  defp another(context) do
    other = dirs(context)
    write(other, "config.yaml", "org: acme\n")
    other
  end

  defp list_keys(context) do
    {:ok, keys} =
      Dump.with_store(context.env, fn store ->
        {:ok, Enum.sort(store.adapter.keys(store.config, ""))}
      end)

    keys
  end

  test "dumps a daemon as it runs, and restores it into an empty store", context do
    context =
      context
      |> Map.put(:store, Wardrik.Store.ETS.new(name: :"store #{context.test}"))
      |> start_daemon()

    path = Path.join(context.root, "wardrik.dump")

    assert {0, said} = wardrik(context, ["dump", path])
    assert said =~ "Saved everything to #{path}"
    assert Bitwise.band(File.stat!(path).mode, 0o077) == 0
    refute File.exists?(path <> ".partial")

    other = another(context)
    assert {0, restored} = wardrik(other, ["restore", path])
    assert restored =~ ~r/Restored \d+ keys/

    keys = list_keys(other)
    assert Enum.any?(keys, &String.starts_with?(&1, "wardrik_daemon/agent_records:"))

    assert failing(other, ["restore", path]) =~ "already holds data"

    again = Path.join(context.root, "again.dump")
    assert {0, _said} = wardrik(other, ["dump", again])
    lines = File.stream!(again)
    assert {:ok, _about} = Wardrik.Store.Dump.check(lines)

    assert {0, printed} = wardrik(other, ["dump"])
    third = another(context)
    assert {0, _restored} = wardrik(third, ["restore", "-"], printed)
    assert list_keys(third) == keys
  end

  test "gives a dump to the admin alone", context do
    context = start_daemon(context)

    {:ok, %{secret: secret}} =
      Tokens.create(context.daemon_store,
        name: "ana",
        subject: "user:acme/@ana",
        expires: DateTime.add(DateTime.utc_now(), 1, :hour)
      )

    {:ok, %{url: url}} =
      context.env["WARDRIK_DATA_HOME"]
      |> Path.join("cli_token")
      |> WardrikDaemon.CLIToken.read()

    refused = fn _part -> flunk("It sent some of the dump.") end
    assert {:error, "forbidden", _why} = Client.dump(%Client{url: url, secret: secret}, refused)
    assert {:error, "unauthorized", _why} = Client.dump(%Client{url: url, secret: "x"}, refused)
  end

  test "refuses a dump from a later release, and a file that isn't one", context do
    other = another(context)
    later = Path.join(context.root, "later.dump")
    File.mkdir_p!(context.root)
    File.write!(later, ~s({"wardrik_dump":1,"release":"99.0.0"}\n{"end":true}\n))
    assert failing(other, ["restore", later]) =~ "Upgrade to 99.0.0 first"

    File.write!(later, "not a dump\n")
    assert failing(other, ["restore", later]) =~ "isn't a dump"
    assert failing(other, ["restore", later <> ".gone"]) =~ "There's no file"
  end
end
