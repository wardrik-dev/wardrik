defmodule Wardrik.Memory do
  @moduledoc """
  The memory this node may use, and how much of it is free, on Linux.

  `Wardrik.Deployment.runtime/1` reports it for each node. To limit how many agents a node runs,
  read [Tune the runtime](tuning.md).

  A container or a Kubernetes pod with a memory limit may use its limit, not the machine's memory.
  The kernel stops a process that goes over its limit, however much memory the machine has free.
  So `read/1` reads the limit from the process's control group, and falls back to the machine's
  memory where no limit is set:

    1. Under cgroup v2, it reads `memory.max` in the process's group and in each group above it,
       and keeps the smallest limit. A group without a limit says `max`.
    2. Under cgroup v1, it reads `memory.limit_in_bytes` in the process's `memory` group.
    3. Where no limit is set, or the limit is more than the machine has, it reads
       `/proc/meminfo`.

  Memory the kernel can reclaim counts as free. Under a limit, that's the group's inactive file
  cache. On the machine, it's what `MemAvailable` counts. Under a limit, the free memory is the
  smaller of what the limit leaves and what the machine has free.

      {:ok, %Wardrik.Memory{total: 17_179_869_184, available: 12_884_901_888}} =
        Wardrik.Memory.read()
  """

  @enforce_keys [:total, :available]
  defstruct [:total, :available]

  @typedoc "Bytes this node may use, and bytes of them that are free."
  @type t() :: %__MODULE__{total: non_neg_integer(), available: non_neg_integer()}

  @doc """
  Reads this node's memory. Returns `{:error, :unknown}` where `/proc/meminfo` can't be read,
  such as on macOS.

  ## Options

    * `:root` - the directory that holds `proc` and `sys`. `"/"` unless set. Tests point it at a
      copy of those files.
  """
  @spec read(keyword()) :: {:ok, t()} | {:error, :unknown}
  def read(opts \\ []) do
    root = Keyword.get(opts, :root, "/")

    with {:ok, machine} <- read_machine(root) do
      group = read_group(root)
      {:ok, apply_limit(machine, group)}
    end
  end

  defp apply_limit(machine, {:ok, %__MODULE__{total: total} = group}) when total < machine.total,
    do: %__MODULE__{total: total, available: min(group.available, machine.available)}

  defp apply_limit(machine, _none), do: machine

  defp read_machine(root) do
    with {:ok, text} <- read_file(root, "proc/meminfo"),
         fields = parse_meminfo(text),
         {:ok, total} <- Map.fetch(fields, "MemTotal") do
      available = Map.get_lazy(fields, "MemAvailable", fn -> estimate_available(fields) end)
      {:ok, %__MODULE__{total: total, available: available}}
    else
      _missing -> {:error, :unknown}
    end
  end

  defp parse_meminfo(text) do
    for line <- String.split(text, "\n"),
        [key, value] <- [String.split(line, ":", parts: 2)],
        [kilobytes | _unit] <- [String.split(value)],
        {number, ""} <- [Integer.parse(kilobytes)],
        into: %{},
        do: {key, number * 1024}
  end

  defp estimate_available(fields),
    do: Map.get(fields, "MemFree", 0) + Map.get(fields, "Cached", 0)

  defp read_group(root) do
    root
    |> Path.join("proc/self/cgroup")
    |> File.read()
    |> read_group_lines(root)
  end

  defp read_group_lines({:ok, text}, root) do
    lines = String.split(text, "\n", trim: true)

    case Enum.find_value(lines, &read_unified_path/1) do
      nil -> read_v1(root, Enum.find_value(lines, &read_memory_path/1))
      path -> read_v2(root, path)
    end
  end

  defp read_group_lines({:error, _reason}, _root), do: :error

  defp read_unified_path("0::" <> path), do: path
  defp read_unified_path(_line), do: nil

  defp read_memory_path(line) do
    with [_id, controllers, path] <- String.split(line, ":", parts: 3),
         true <- "memory" in String.split(controllers, ",") do
      path
    else
      _other -> nil
    end
  end

  defp read_v2(root, path) do
    mount = Path.join(root, "sys/fs/cgroup")
    group = visible_group(mount, path)

    limits =
      group
      |> enclosing_groups(mount)
      |> Enum.flat_map(&read_number(&1, "memory.max"))

    with [_limit | _rest] <- limits,
         [usage] <- read_number(group, "memory.current") do
      limit = Enum.min(limits)
      inactive = read_stat(group, "inactive_file")
      {:ok, build(limit, usage, inactive)}
    else
      _none -> :error
    end
  end

  defp read_v1(_root, nil), do: :error

  defp read_v1(root, path) do
    mount = Path.join(root, "sys/fs/cgroup/memory")
    group = visible_group(mount, path)

    with [limit] <- read_number(group, "memory.limit_in_bytes"),
         [usage] <- read_number(group, "memory.usage_in_bytes") do
      inactive = read_stat(group, "total_inactive_file")
      {:ok, build(limit, usage, inactive)}
    else
      _none -> :error
    end
  end

  defp build(limit, usage, inactive) do
    used = max(usage - inactive, 0)
    %__MODULE__{total: limit, available: max(limit - used, 0)}
  end

  defp visible_group(mount, path) do
    group = Path.join(mount, path)

    if File.dir?(group), do: group, else: mount
  end

  defp enclosing_groups(group, mount) do
    parent = Path.dirname(group)

    if group == mount or not String.starts_with?(group, mount),
      do: [group],
      else: [group | enclosing_groups(parent, mount)]
  end

  defp read_number(group, file) do
    with {:ok, text} <- read_file(group, file),
         {number, _rest} <- parse_number(text) do
      [number]
    else
      _none -> []
    end
  end

  defp read_stat(group, key) do
    with {:ok, text} <- read_file(group, "memory.stat"),
         [_line, bytes] <- Regex.run(~r/^#{key} (\d+)$/m, text) do
      String.to_integer(bytes)
    else
      _none -> 0
    end
  end

  defp read_file(directory, file) do
    directory
    |> Path.join(file)
    |> File.read()
  end

  defp parse_number(text) do
    text
    |> String.trim()
    |> Integer.parse()
  end
end
