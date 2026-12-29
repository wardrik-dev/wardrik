defmodule WardrikDaemon.Doctor.DiskTest do
  use ExUnit.Case, async: true

  alias WardrikDaemon.Doctor.Disk

  @gb 1024 * 1024

  test "reads the disk that holds a directory" do
    assert {status, "storage", found} = Disk.check(System.tmp_dir!())
    assert status in [:ok, :warn, :fail]
    assert found =~ ~r/B left/
  end

  test "says how much room is left" do
    assert Disk.judge({~c"/", 100 * @gb, 40 * @gb, 60}, "/data") ==
             {:ok, "storage",
              "keeps everything on this node's disk, under /data, with 40.0 GB left"}
  end

  test "warns when 80% of the disk is in use, and fails when 95% is" do
    assert {:ok, _name, _found} = Disk.judge({~c"/", 100 * @gb, 21 * @gb, 79}, "/data")

    assert {:warn, "storage", "the disk that holds /data is 80% full, with 20.0 GB left" <> _} =
             Disk.judge({~c"/", 100 * @gb, 20 * @gb, 80}, "/data")

    assert {:fail, "storage", "the disk that holds /data is 95% full, with 5.0 GB left" <> _} =
             Disk.judge({~c"/", 100 * @gb, 5 * @gb, 95}, "/data")
  end

  test "gives a size under a gigabyte in megabytes" do
    assert {:fail, "storage", "the disk that holds /data is 99% full, with 32 MB left" <> _} =
             Disk.judge({~c"/", 3 * @gb, 32 * 1024, 99}, "/data")
  end

  test "says only where the store is when the disk's size isn't known" do
    assert {:ok, "storage", "keeps everything on this node's disk, under /none"} =
             Disk.check("/none")
  end
end
