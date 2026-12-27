defmodule Wardrik.MemoryTest do
  use ExUnit.Case, async: true

  alias Wardrik.Memory

  @gib 1024 * 1024 * 1024
  @machine 65_536_000 * 1024

  @meminfo """
  MemTotal:       65536000 kB
  MemFree:         1024000 kB
  MemAvailable:   32768000 kB
  Cached:         20480000 kB
  """

  @moduletag :tmp_dir

  defp write(root, files) do
    for {path, text} <- files do
      file = Path.join(root, path)

      file
      |> Path.dirname()
      |> File.mkdir_p!()

      File.write!(file, text)
    end

    root
  end

  test "reads the machine's memory where the process has no control group", %{tmp_dir: root} do
    write(root, %{"proc/meminfo" => @meminfo})

    assert Memory.read(root: root) ==
             {:ok, %Memory{total: 65_536_000 * 1024, available: 32_768_000 * 1024}}
  end

  test "counts free memory and file cache as free where MemAvailable is missing", %{
    tmp_dir: root
  } do
    write(root, %{"proc/meminfo" => "MemTotal: 2048 kB\nMemFree: 512 kB\nCached: 256 kB\n"})

    assert {:ok, %Memory{total: 2_097_152, available: 786_432}} = Memory.read(root: root)
  end

  test "reads the limit of a container's own cgroup v2 group", %{tmp_dir: root} do
    write(root, %{
      "proc/meminfo" => @meminfo,
      "proc/self/cgroup" => "0::/\n",
      "sys/fs/cgroup/memory.max" => "#{16 * @gib}\n",
      "sys/fs/cgroup/memory.current" => "#{6 * @gib}\n",
      "sys/fs/cgroup/memory.stat" => "anon #{4 * @gib}\ninactive_file #{@gib}\nactive_file 0\n"
    })

    assert Memory.read(root: root) == {:ok, %Memory{total: 16 * @gib, available: 11 * @gib}}
  end

  test "counts only what the machine has free where a limit leaves more", %{tmp_dir: root} do
    write(root, %{
      "proc/meminfo" => "MemTotal: #{64 * 1024 * 1024} kB\nMemAvailable: #{1024 * 1024} kB\n",
      "proc/self/cgroup" => "0::/\n",
      "sys/fs/cgroup/memory.max" => "#{16 * @gib}\n",
      "sys/fs/cgroup/memory.current" => "#{@gib}\n"
    })

    assert Memory.read(root: root) == {:ok, %Memory{total: 16 * @gib, available: @gib}}
  end

  test "keeps the smallest limit of a cgroup v2 group and the groups above it", %{tmp_dir: root} do
    pod = "sys/fs/cgroup/kubepods.slice/kubepods-pod1.slice"

    write(root, %{
      "proc/meminfo" => @meminfo,
      "proc/self/cgroup" => "0::/kubepods.slice/kubepods-pod1.slice/cri-1.scope\n",
      "sys/fs/cgroup/kubepods.slice/memory.max" => "#{32 * @gib}\n",
      "#{pod}/memory.max" => "#{2 * @gib}\n",
      "#{pod}/cri-1.scope/memory.max" => "max\n",
      "#{pod}/cri-1.scope/memory.current" => "#{@gib}\n"
    })

    assert Memory.read(root: root) == {:ok, %Memory{total: 2 * @gib, available: @gib}}
  end

  test "reads the machine's memory where a cgroup v2 group says max", %{tmp_dir: root} do
    write(root, %{
      "proc/meminfo" => @meminfo,
      "proc/self/cgroup" => "0::/\n",
      "sys/fs/cgroup/memory.max" => "max\n",
      "sys/fs/cgroup/memory.current" => "#{@gib}\n"
    })

    assert {:ok, %Memory{total: @machine}} = Memory.read(root: root)
  end

  test "reads the limit of a cgroup v1 memory group", %{tmp_dir: root} do
    write(root, %{
      "proc/meminfo" => @meminfo,
      "proc/self/cgroup" => "12:cpu,cpuacct:/docker/abc\n4:memory:/docker/abc\n",
      "sys/fs/cgroup/memory/docker/abc/memory.limit_in_bytes" => "#{4 * @gib}\n",
      "sys/fs/cgroup/memory/docker/abc/memory.usage_in_bytes" => "#{3 * @gib}\n",
      "sys/fs/cgroup/memory/docker/abc/memory.stat" => "total_inactive_file #{@gib}\n"
    })

    assert Memory.read(root: root) == {:ok, %Memory{total: 4 * @gib, available: 2 * @gib}}
  end

  test "reads a cgroup v1 container's group at the mount when its path isn't there", %{
    tmp_dir: root
  } do
    write(root, %{
      "proc/meminfo" => @meminfo,
      "proc/self/cgroup" => "4:memory:/docker/abc\n",
      "sys/fs/cgroup/memory/memory.limit_in_bytes" => "#{4 * @gib}\n",
      "sys/fs/cgroup/memory/memory.usage_in_bytes" => "#{5 * @gib}\n"
    })

    assert Memory.read(root: root) == {:ok, %Memory{total: 4 * @gib, available: 0}}
  end

  test "reads the machine's memory where cgroup v1 sets no limit", %{tmp_dir: root} do
    write(root, %{
      "proc/meminfo" => @meminfo,
      "proc/self/cgroup" => "4:memory:/\n",
      "sys/fs/cgroup/memory/memory.limit_in_bytes" => "9223372036854771712\n",
      "sys/fs/cgroup/memory/memory.usage_in_bytes" => "#{@gib}\n"
    })

    assert {:ok, %Memory{total: @machine}} = Memory.read(root: root)
  end

  test "returns an error where there is no /proc/meminfo", %{tmp_dir: root} do
    assert Memory.read(root: root) == {:error, :unknown}
  end
end
