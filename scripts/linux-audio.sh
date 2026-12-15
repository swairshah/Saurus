#!/bin/sh
# Offline, RAM-backed test guest only. No physical audio inputs or outputs.
set -eu
test "$SAURUS_AUDIO_GUEST" = 1
test ! -e /dev/snd
export PATH=/pulse:/usr/bin:/bin LD_LIBRARY_PATH=/pulse
export HOME=/tmp/pa-home XDG_RUNTIME_DIR=/run/pulse-lab
mkdir -m 700 "$HOME" "$XDG_RUNTIME_DIR"
export PULSE_SERVER="unix:$XDG_RUNTIME_DIR/native"
pulseaudio -n --daemonize=no --realtime=no --exit-idle-time=-1 --use-pid-file=no \
  --disable-shm=yes --dl-search-path=/pulse --log-target=stderr \
  -L "module-native-protocol-unix socket=$XDG_RUNTIME_DIR/native" \
  -L "module-null-sink sink_name=original" > /tmp/pulse.log 2>&1 &
pa=$!
for i in $(seq 1 100); do [ -S "$XDG_RUNTIME_DIR/native" ] && break; sleep .04; done
pactl info >/dev/null || { cat /tmp/pulse.log; exit 1; }
trap 'echo PULSE-FAILED; tail -8 /tmp/pulse.log; tail -8 /tmp/stream.log' EXIT
wait_sink() {
  for i in $(seq 1 100); do
    case "$(pactl get-default-sink)" in "$1"*) return 0;; esac
    sleep .04
  done
  pactl list short sinks;return 1
}
clean_audio() {
  for i in $(seq 1 120);do
    if ! pactl list short modules | grep -q 'module-pipe-';then return 0;fi
    sleep .04
  done
  pactl list short modules;return 1
}
for arch in "$@";do
  emulator=
  if [ "$arch" = amd64 ];then emulator=/qemu;fi
  export SAURUS_HOME="/tmp/stream-$arch" SAURUS_CONFIG="/tmp/lab.lua"
  export SAURUS_SOCKET="$SAURUS_HOME/server.sock"
  mkdir -m 700 "$SAURUS_HOME"
  touch "$SAURUS_CONFIG"
  $emulator "/saurus-$arch" server run --state-dir "$SAURUS_HOME/data" \
    --listen "unix://$SAURUS_SOCKET" --config "$SAURUS_CONFIG" >/tmp/stream.log 2>&1 &
  daemon=$!
  for i in $(seq 1 120);do [ -S "$SAURUS_SOCKET" ] && break; sleep .04;done
  test -S "$SAURUS_SOCKET"
  cli() { $emulator "/saurus-$arch" "$@"; }
  cli new sound --shell=none -- /bin/cat >/dev/null
  echo "Testing virtual devices on $arch"
  yes '123456789ABCDEFG' | head -c 32000 > /tmp/audio-in
  cli microphone send --wait -s sound - < /tmp/audio-in &
  sender=$!
  for i in $(seq 1 140);do
    source=$(pactl list short sources | awk '/saurus_microphone_/{print $2;exit}')
    [ -n "$source" ] && break
    sleep .04
  done
  test -n "$source"
  cli microphone status -s sound --json | grep -q '"listening":false'
  kill -0 "$sender"
  pacat --device="$source" --record --raw --channels=1 --rate=16000 \
    --format=s16le --latency-msec=15 >/tmp/audio-out 2>/tmp/recorder.log &
  recorder=$!
  for i in $(seq 1 180);do kill -0 "$sender" 2>/dev/null || break; sleep .04;done
  if kill -0 "$sender" 2>/dev/null;then echo "Sender stalled"; exit 1;fi
  wait "$sender"
  clean_audio
  kill "$recorder" 2>/dev/null || true
  cmp /tmp/audio-in /tmp/audio-out
  test "$(pactl get-default-source)" = "original.monitor"
  echo "Microphone waited for a listener and delivered the exact 32000 bytes."
  cli speaker record --duration 2s -s sound - >/tmp/speaker-out &
  receiver=$!
  wait_sink saurus_speaker_
  cli speaker status -s sound --json | grep -q '"streaming":true'
  yes 'ZZXXYYWW'|head -c 48000 > /tmp/speaker-in
  pacat --playback --raw --channels=2 --rate=48000 --format=s16le \
    --latency-msec=25 </tmp/speaker-in
  wait "$receiver"
  clean_audio
  wait_sink original
  size=$(wc -c </tmp/speaker-out)
  test "$size" -ge 364800 && test "$size" -le 403200
  tr -d '\000' </tmp/speaker-out > /tmp/decoded
  cmp /tmp/decoded /tmp/speaker-in
  echo "Speaker delivered the exact 48000 bytes plus silence and restored the previous default."
  alt=$(pactl load-module module-null-sink sink_name=manual)
  cli speaker record --duration 900ms -s sound - >/tmp/quiet &
  receiver=$!
  wait_sink saurus_speaker_
  pactl set-default-sink manual
  wait "$receiver"
  clean_audio
  wait_sink manual
  test "$(wc -c </tmp/quiet)" -gt 150000
  test "$(tr -d '\000' </tmp/quiet | wc -c)" -eq 0
  pactl set-default-sink original
  pactl unload-module "$alt"
  # Disconnect a listener before its requested recording time.
  $emulator "/saurus-$arch" speaker record --duration 20s -s sound - >/dev/null &
  receiver=$!
  wait_sink saurus_speaker_
  kill "$receiver"
  wait "$receiver" 2>/dev/null || true
  clean_audio
  wait_sink original
  cli speaker record --duration 20s -s sound - >/dev/null 2>&1 &
  receiver=$!
  wait_sink saurus_speaker_
  kill -TERM "$daemon"
  wait "$daemon"
  wait "$receiver" 2>/dev/null || true
  clean_audio
  wait_sink original
  echo "Manual selection, client disconnect and server shutdown passed on $arch."
done
kill "$pa"
wait "$pa"
trap - EXIT
echo PULSE-PASS

