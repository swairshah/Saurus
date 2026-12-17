# Linux service

Part of the [Saurus manual](../../README.md#manual).

Saurus runs a personal server under your Linux account. If two accounts use the same machine, add each SSH address as a separate host in **Settings → Remote Hosts**. For example, `ssh://alice@buildbox` and `ssh://bob@buildbox` open separate sets of sessions. Each account has its own server, Lua configuration and file permissions. Install the service under each account that needs it.

Rex also offers a [Login Server](https://www.superlogical.com/rex/docs/linux/login-server) that maps a caller to an allowed Linux account through one endpoint. Saurus does not implement that service.

Run `saurus server install --dry-run` to inspect a proposed [systemd socket](https://www.freedesktop.org/software/systemd/man/latest/systemd.socket.html) and user service. With an existing Linux binary in its permanent location, `saurus server install --user` enables socket activation at login. Leave off `--user` to also request [account lingering](https://www.freedesktop.org/software/systemd/man/latest/loginctl.html) for startup at boot. Optional daemon flags follow `--`, for example `-- --config /absolute/path/to/init.lua --max-sessions 12`. The socket uses the default Saurus profile. An existing standalone daemon must be stopped before the service can use that socket.

`saurus server uninstall` stops the managed server, ending its PTYs, and removes its units. It leaves account lingering as configured. The commands refuse to replace modified or unmanaged files. For a remote Linux machine with Saurus on its SSH PATH, append `ssh://user@host` before the optional daemon flags. The remote command asks for confirmation unless `--yes` or `--dry-run` is supplied. This does not distribute binaries or set up a system-wide package.
