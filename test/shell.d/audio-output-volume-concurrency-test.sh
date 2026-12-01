#!/bin/bash

set -euo pipefail

# Keep volume-key repeats from opening overlapping PipeWire clients.
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/base-test.sh"

require_command flock

test_dir=$(mktemp -d)
trap 'rm -rf "$test_dir"' EXIT

mkdir -p "$test_dir/bin" "$test_dir/runtime"
call_log="$test_dir/calls"
export AUDIO_VOLUME_CALL_LOG="$call_log"
export AUDIO_TEST_DIR="$test_dir"
printf '50\n' >"$test_dir/volume"

cat >"$test_dir/bin/omarchy-audio-output-sink" <<'SH'
#!/bin/bash
printf '%s\n' sink >>"$AUDIO_VOLUME_CALL_LOG"
printf '%s\n' test_sink
SH

cat >"$test_dir/bin/pactl" <<'SH'
#!/bin/bash
printf 'pactl %s\n' "$*" >>"$AUDIO_VOLUME_CALL_LOG"

case "$1" in
get-sink-volume)
  if [[ -e $AUDIO_TEST_DIR/pause-read ]]; then
    rm "$AUDIO_TEST_DIR/pause-read"
    echo ready >"$AUDIO_TEST_DIR/ready"
    read -r -t 10 <"$AUDIO_TEST_DIR/resume" || exit 1
  fi
  printf 'Volume: front-left: %s%%\n' "$(<"$AUDIO_TEST_DIR/volume")"
  ;;
set-sink-volume)
  printf '%s\n' "${3%\%}" >"$AUDIO_TEST_DIR/volume"
  ;;
get-sink-mute)
  printf '%s\n' 'Mute: no'
  ;;
esac
SH

cat >"$test_dir/bin/omarchy-osd" <<'SH'
#!/bin/bash
printf 'osd %s\n' "$*" >>"$AUDIO_VOLUME_CALL_LOG"
SH

chmod +x "$test_dir/bin/omarchy-audio-output-sink" "$test_dir/bin/pactl" "$test_dir/bin/omarchy-osd"

export PATH="$test_dir/bin:$PATH" XDG_RUNTIME_DIR="$test_dir/runtime"
volume="$ROOT/bin/omarchy-audio-output-volume"

# Pause the first read while the apply lock is held, then send another key press.
mkfifo "$test_dir/ready" "$test_dir/resume"
exec {ready_fd}<>"$test_dir/ready" {resume_fd}<>"$test_dir/resume"
touch "$test_dir/pause-read"
timeout -k 2 30 "$volume" raise &
first_pid=$!
read -r -t 10 -u "$ready_fd" || fail "first adjustment reaches the audio client"

: >"$call_log"
timeout 10 "$volume" raise || fail "a second key press queues without blocking"
if grep -Eq '^(pactl|osd) ' "$call_log"; then
  fail "a queued adjustment leaves volume control to the active process"
fi

timeout 10 "$volume" mute-toggle || fail "mute remains responsive during a volume adjustment"
grep -Fx 'pactl set-sink-mute test_sink toggle' "$call_log" >/dev/null || fail "mute toggles during an adjustment"
pass "mute remains responsive during a volume adjustment"

echo resume >&"$resume_fd"
wait "$first_pid" || fail "first adjustment finishes after both key presses"
[[ $(<"$test_dir/volume") == 60 ]] || fail "both volume key presses take effect"
grep -Fx 'osd -i volume-high -p 60' "$call_log" >/dev/null || fail "OSD shows the final volume"
pass "overlapping volume key presses both take effect"
