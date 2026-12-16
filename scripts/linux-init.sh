#!/bin/sh
export PATH=/usr/bin:/bin HOME=/root SHELL=/bin/sh TERM=xterm-256color
/bin/busybox --install -s /usr/bin
mount -t devtmpfs devtmpfs /dev
mkdir -p /dev/pts /dev/shm
mount -t devpts devpts /dev/pts
mount -t proc proc /proc
mount -t sysfs sysfs /sys
echo 'root:x:0:0:root:/root:/bin/sh' >/etc/passwd
echo 'root:x:0:' >/etc/group
echo '127.0.0.1 localhost' > /etc/hosts
hostname saurus
ip link set lo up
uname -mrs
set -e
trap 'echo TEST-FAILED; poweroff -f' EXIT
for arch in arm64 amd64; do
    echo "Testing $arch"
    emulator=
    if [ "$arch" = amd64 ]; then emulator=/qemu; fi
    # Run the two TLS probes separately once the private server is listening.
    SAURUS_TEST_OFFLINE=1 SAURUS_TEST_EMULATOR="$emulator" $emulator "/$arch.test" \
        -test.v -test.timeout=75s -test.skip='^(TestHostPortAttachment|TestFirstInputOverTLS)$'
    export SAURUS_HOME="/tmp/$arch" SAURUS_SOCKET="/tmp/$arch/server.sock" SAURUS_CONFIG=/init.lua
    mkdir -m 700 "$SAURUS_HOME"
    cli() { $emulator "/saurus-$arch" "$@"; }
    cli version
    cli server install --user --dry-run --json -- --no-fs | grep -q 'saurus.socket'
    # QEMU user mode needs an explicit launcher for each amd64 executable.
    plugins="/tmp/blocks-$arch"
    mkdir -m 700 "$plugins"
    printf '#!/bin/sh\nexec %s /counter-%s\n' "$emulator" "$arch" >"$plugins/counter"
    chmod 700 "$plugins/counter"
    $emulator "/saurus-$arch" server run --block-dir "$plugins" --state-dir "$SAURUS_HOME/data" --listen "unix://$SAURUS_SOCKET" --config /init.lua &
    daemon=$!
    for i in $(seq 1 120); do [ -S "$SAURUS_SOCKET" ] && break; sleep .05; done
    test -S "$SAURUS_SOCKET"
    kill -0 "$daemon"
    cli new work --shell=none --json -- /bin/cat >/tmp/out
    block=$(sed -n 's/.*"block_id"[ ]*:[ ]*"\([^"]*\)".*/\1/p' /tmp/out |head -1)
    test -n "$block"
    cli do -s work -e 'local target=assert(rex.session.new_block{flavor="org.example.counter.default", options={begin=35}})
        local counter=assert(rex.block(target.block_id))
        assert(counter:add({amount=7}).number==42)
        print(target.block_id)' >/tmp/counter
    counter=$(head -1 /tmp/counter)
    test -n "$counter"
    cli api call server.plugin_restart '{"name":"counter"}' >/tmp/restarted
    cli block call value -b "$counter" | grep -q '"number":42'
    cli block close "$counter"
    echo "Linux $arch plugin call, restart and restore passed"
    cli whoami --json | grep -q '"uid": 0'
    # The directory runs a child copy of the CLI for each bridge. This
    # guest has no binfmt_misc handler for x86 executables.
    if [ "$arch" = arm64 ]; then
        cli home --json | grep -q '"this_machine":true'
        cli hosts add Desk "unix://$SAURUS_SOCKET"
        cli hosts check Desk --json | grep -q '"status":"reachable"'
        cli hosts remove Desk
        echo 'Linux home and saved host checks passed'
    fi
    cli block call process -b "$block" > /tmp/metadata
    grep -q '"user_id":0' /tmp/metadata
    grep -q '"last_exit":null' /tmp/metadata
    cli send -b "$block" "linux-$arch-界"
    cli send-key -b "$block" Enter
    sleep .1
    cli capture -b "$block" --trim | grep "linux-$arch-界"
    cli do -e 'return rex.exec({"/bin/echo","ready"}).stdout' | grep ready
    cli keymap --json | grep -q work_pair
    (
        cli new TLS --shell=none --json -- /bin/sh -c 'stty raw -echo; printf "TLS>"; exec /bin/cat' >/tmp/tls
        sid=$(sed -n 's/.*"session_id"[ ]*:[ ]*"\([^"]*\)".*/\1/p' /tmp/tls)
        bid=$(sed -n 's/.*"block_id"[ ]*:[ ]*"\([^"]*\)".*/\1/p' /tmp/tls)
        test -n "$sid" && test -n "$bid"
        export SAURUS_TEST_TLS_SOCKET="$SAURUS_SOCKET" SAURUS_TEST_TLS_SESSION="$sid" SAURUS_TEST_TLS_BLOCK="$bid"
        $emulator "/$arch.test" -test.v -test.timeout=15s -test.run='^TestHostPortAttachment$'
        # Keep the temporary certificate roots private to each probe.
        for launch in 0 1; do
            GODEBUG=x509usefallbackroots=1 SAURUS_TEST_TLS_LAUNCH="$launch" \
                $emulator "/$arch.test" -test.v -test.timeout=15s -test.run='^TestFirstInputOverTLS$'
        done
    )
    kill -TERM "$daemon"
    wait "$daemon"
    echo "Passed $arch"
done
SAURUS_AUDIO_GUEST=1 sh /check-audio.sh arm64 amd64
trap - EXIT
echo ALL-PASS
poweroff -f
