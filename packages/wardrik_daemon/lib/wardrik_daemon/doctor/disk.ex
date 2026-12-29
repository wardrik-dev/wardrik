defmodule WardrikDaemon.Doctor.Disk do
  @moduledoc """
  Checks that the disk which holds the daemon's store has room left.

  A disk store can't write to a full disk, so requests that write fail until there is room again,
  and the daemon can stop. The check warns when 80% of the disk is in use, and fails when 95% is.
  """

  alias WardrikDaemon.Doctor

  @nearly_full 80
  @full 95

  @typedoc "What `:disksup.get_disk_info/1` returns for a path: its disk, sizes in KiB and percent used."
  @type info() :: {charlist(), non_neg_integer(), non_neg_integer(), non_neg_integer()}

  @doc "Checks the disk that holds `dir`."
  @spec check(Path.t()) :: Doctor.check()
  def check(dir) do
    {:ok, _started} = Application.ensure_all_started(:os_mon)

    [info] =
      dir
      |> String.to_charlist()
      |> :disksup.get_disk_info()

    judge(info, dir)
  end

  @doc "Returns the check for the disk that `info` describes, which holds `dir`."
  @spec judge(info(), Path.t()) :: Doctor.check()
  def judge({_disk, 0, _available, _percent}, dir),
    do: {:ok, "storage", "keeps everything on this node's disk, under #{dir}"}

  def judge({_disk, _total, available, percent}, dir) when percent >= @full,
    do:
      {:fail, "storage",
       "the disk that holds #{dir} is #{percent}% full, with #{format_size(available)} left. " <>
         "Writes fail when the disk is full. Free some space, or move the store to a larger disk"}

  def judge({_disk, _total, available, percent}, dir) when percent >= @nearly_full,
    do:
      {:warn, "storage",
       "the disk that holds #{dir} is #{percent}% full, with #{format_size(available)} left. " <>
         "Free some space, or move the store to a larger disk"}

  def judge({_disk, _total, available, _percent}, dir),
    do:
      {:ok, "storage",
       "keeps everything on this node's disk, under #{dir}, with #{format_size(available)} left"}

  defp format_size(kib) when kib < 1024 * 1024, do: "#{div(kib, 1024)} MB"
  defp format_size(kib), do: "#{Float.round(kib / 1024 / 1024, 1)} GB"
end
