#!/bin/sh
# summary: Start a job, or find it if it already started, and wait for it. Prints finished with its exit status, running, lost or failed, then its output.
# args: <key> <directory> <command> <seconds to wait> <text of job-start.sh>

jobs="$HOME/.wardrik/jobs"
job="$jobs/$1"
boot=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)
failure=$(mkdir -p "$jobs" "$2" 2>&1 && cd "$2" 2>&1) || { echo failed; echo "$failure"; exit 0; }
cd "$2" || exit 1

if mkdir "$job" 2>/dev/null; then
  printf %s "$boot" > "$job/boot"
  setsid sh -c "$5" sh "$job" "$3" > "$job/output" 2>&1 < /dev/null &
fi

end=$(( $(date +%s) + $4 ))
state=
while [ ! -f "$job/status" ] && [ -z "$state" ]; do
  pid=$(cat "$job/pid" 2>/dev/null)
  if [ -n "$pid" ] && [ "$(cat "$job/boot")" != "$boot" ]; then state=lost
  elif [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; then state=lost
  elif [ "$(date +%s)" -ge "$end" ]; then state=running
  else sleep 0.2
  fi
done

if [ -f "$job/status" ]; then echo "finished $(cat "$job/status")"; else echo "$state"; fi
size=$(wc -c < "$job/output")
if [ "$size" -le 60000 ]; then cat "$job/output"
else
  head -c 45000 "$job/output"
  printf '\n\n[%s bytes are left out here. The whole output is in %s.]\n\n' "$((size - 60000))" "$job/output"
  tail -c 15000 "$job/output"
fi
