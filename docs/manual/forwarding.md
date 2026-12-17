# File transfer and forwarding

Part of the [Saurus manual](../../README.md#manual).

## Copying files

Use `:` on the server side of a copy. With a native server connection, the command opens a temporary file pane in the first listed session and removes it when the copy ends. Use `-s` to choose a session. The server needs at least one session.

```sh
saurus -S machine.example.ts.net cp -s work report.pdf :report.pdf
saurus -S machine.example.ts.net cp -r :results ./results
```

If only a file download drops, `saurus cp` and Quick Look try once to continue from the last complete chunk. This works when the server still has the file open and agrees on the exact byte count. If recovery fails, retry the copy or reopen the preview. Saurus waits for the server to confirm success before replacing files in a download. It never automatically resends an upload.

## Open or share a service

With a remote session selected, use **Forward Port…** in the command palette. Enter a port, a `host:port` pair, or an HTTP or HTTPS URL. Use `8080:3000` to listen specifically on local port 8080 and connect to remote port 3000. For a running forward, press Return to open it or Option-Return to close it. **Close Port Forward…** lists the app’s forwards across all hosts. Saved ports in **Settings → Remote Hosts** still use the same port on both sides.

Use the following commands in separate terminals. Replace `HOST` with the remote endpoint, `SESSION` with the session label or ID, and `BLOCK` with a terminal label or ID. Keep the command running while using its URL. Press Ctrl-C to release the forward.

```sh
# Open the remote web app in this Mac’s browser.
./dist/saurus -S HOST forward open -s SESSION 'http://localhost:3000/docs?q=one#intro'

# Print a local URL for the service listening in a remote terminal.
./dist/saurus -S HOST forward open --url-only BLOCK

# Give the remote session a URL for a service running on this Mac.
./dist/saurus -S HOST forward share -s SESSION 3000
```

If several ports are listening in the terminal, select one by running `forward open` with a specific port. You can also supply a hostname or a bracketed IPv6 address with a port. Paths, queries and fragments stay in the generated URL. Forwarding leaves HTTPS certificates unchanged, so the certificate must be valid for the hostname used in the browser.

Both commands default to a free loopback port. Use `--port` for a fixed listening port. **Using `--bind '*'` exposes the listener to other machines that can reach it.** Over SSH, `open` and `share` need the remote `saurus` command and OpenSSH Unix socket forwarding. For explicit TCP or Unix socket mappings, use `forward new -L 8080:127.0.0.1:3000` or `-R` for the reverse direction.

## Recovering port forwards

On a native HTTPS or Unix socket connection, the forwarding helper registers the short hostname as its client label. If the control connection drops, the helper tries to resume its original client before reclaiming the session’s forwards by ID. Listeners keep their assigned ports. Reconnect any open connections to those ports. If the helper itself was killed, run the same fixed mapping again on that machine to reclaim the idle forward. Starting a new command with port 0 requests a new port.

If just the data connection drops after your program closes its sending side, Saurus tries to finish reading the reply from the original destination. While your program can still send data, Saurus closes the interrupted connection to avoid repeating any part of a request.

Use `./dist/saurus forward ls -A` to see all sessions. A disconnected helper appears as `away` while its client record exists. Saurus keeps that record for one minute. After expiry, `forward close -s SESSION --orphaned` removes abandoned forwards from that session. To close specific forwards, supply their short or full IDs. Use `forward close -s SESSION --all` to close every forward in that session, including live ones.

For Unix sockets, use an absolute path or `~/` on the server. Quote the mapping so your shell leaves the server path intact. The local side also accepts relative paths such as `./dist/saurus forward new -L './client.sock:~/service.sock'`. Native recovery applies to Rex and Saurus servers. SSH forwards use the system SSH client and follow its connection lifetime.

## Forward an SSH agent to a session

Only enable forwarding on a trusted server. Anyone able to access the socket as the remote account can ask your agent to sign requests while the connection is active. See [OpenSSH's forwarding guidance](https://man.openbsd.org/ssh_config#ForwardAgent) and the [Rex CLI reference](https://www.superlogical.com/rex/docs/reference/cli).

Run this on the machine with the agent. Replace `HOST` with the saved host or endpoint and `SESSION` with a session name or ID.

```sh
./dist/saurus -S HOST forward ssh-agent -s SESSION
```

It uses `SSH_AUTH_SOCK` by default. Add `--agent /absolute/path/to/socket` to choose a different agent. This is separate from the SSH login agent in Settings. Native HTTPS and Unix socket connections work with either Rex or Saurus. For `ssh://`, install the matching Saurus CLI on the remote host and start its server first. The dedicated OpenSSH connection lasts as long as the command runs.

One forward serves existing and new panes in that session. Moving a window switches its panes to the destination session's agent. Shells that override `SSH_AUTH_SOCK` keep their own setting. Panes launched by an older Saurus server need to be reopened under the updated server. Save your work before restarting a server.

Press Control-C to restore the server's usual agent. Starting a second forward replaces the first. A native client automatically retries a network interruption. If it exits unexpectedly, rerun the command to reclaim the idle forward, or use `./dist/saurus -S HOST forward ls -s SESSION` and `./dist/saurus -S HOST forward close -s SESSION ID`. A reclaimed forward can still list its original socket path. Connections use the agent selected by the current command.
