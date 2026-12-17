# Audio

Part of the [Saurus manual](../../README.md#manual).

Both CLIs can use the network side of a Saurus audio block. The Mac bundle contains an experimental Core Audio plug-in. It stays inside the app until explicitly installed. The release tests load it in an isolated host and do not change system audio, capture the microphone or request permission.

Check the exact bundle and installation plan with `./dist/saurus microphone install --dry-run`. Installation with `sudo ./dist/saurus microphone install` adds both devices in `/Library/Audio/Plug-Ins/HAL/SaurusAudio.driver` and restarts Core Audio, briefly interrupting all audio. Repeating it with identical files leaves the service alone. The helper only accepts a driver matching the digest embedded at build time. The bundle is ad hoc signed and system-wide loading has not been verified. To remove it, remove that specific bundle as an administrator and restart the Mac.

With the driver loaded, choose **Saurus Microphone** in a recording app and use `saurus microphone send --wait -s demo input.wav` on the client. For the other direction, `saurus microphone access` requests macOS audio input permission for the server. Route playback to **Saurus Speaker** and run `saurus speaker record -s demo --duration 10s recorded.wav`. The server checks the virtual device identifiers, direction, format and transport. It never falls back to the physical microphone or automatically changes your system output. Only use these devices on a trusted system. Other programs can read virtual input or send sound to a virtual output.

## Linux virtual devices

The Linux helper uses [pactl](https://man.archlinux.org/man/pactl.1.en) with the server user's local PulseAudio socket. The sound server must support [module-pipe-source](https://docs.pipewire.org/page_pulse_module_pipe_source.html) and [module-pipe-sink](https://docs.pipewire.org/page_pulse_module_pipe_sink.html). Leave `PULSE_SERVER` unset for the standard socket in `$XDG_RUNTIME_DIR/pulse/native`, or set it to a local `unix:/absolute/path` before starting Saurus. Audio data goes through named pipes in a private directory. No physical capture device is opened.

Run `saurus microphone send --wait -s demo input.wav` from the client. On the Linux host, select **Saurus Microphone** in the recording program. The sender waits for the program to start recording. Removing the source restores the original input if PulseAudio selected the virtual source automatically.

**While a client records the speaker, Saurus Speaker becomes the Linux user's default output.** Audio from other programs using that output can reach the listening client. Only allow trusted clients on that server. When recording ends, Saurus restores the previous default if the virtual speaker is still selected. It respects a different output chosen during recording. Existing playback streams pinned to another output must be switched in the playback program.

Set `SAURUS_PULSE_DEFAULT_SINK=0` before starting the server to select the speaker manually. Set `SAURUS_AUDIO=pipe` to use only the explicit pipes below. A missing sound server, unavailable pipe modules or a denied connection can be diagnosed with the session's `microphone status` or `speaker status`. A forced process kill can leave a sound module loaded.

## Software pipes

The local software pipe works without installing a driver on either Mac or Linux.

Use two shells on a running session named `demo`. Start the first command on the server, then run the second from the connecting client.

```sh
./dist/saurus microphone listen -s demo received.wav
./dist/saurus microphone send -s demo --wait input.wav
```

The microphone takes mono, 16 kHz, 16-bit PCM. To send audio in the other direction, use a stereo, 48 kHz, 16-bit PCM WAV file.

```sh
./dist/saurus speaker play -s demo stereo.wav
./dist/saurus speaker record -s demo --duration 10s recorded.wav
```

Use `-` for raw little-endian PCM on stdin or stdout. Use a fresh filename for output. A stream ends when either end disconnects. A listener should trust the other clients on its server since another client can take control of an audio block. Check the block with `saurus microphone status -s demo` or `saurus speaker status -s demo`. Add `--json` to inspect the owner and streaming state.
