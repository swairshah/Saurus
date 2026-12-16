# Remote terminal performance

We ran Saurus on a Mac against Rex Server from Rex build 2435. A local relay added 60 ms of delay in each direction. The comparison measures changes in Saurus. Actual display time, bandwidth limits, loss, tailnet routing and the Rex Mac app are outside these measurements.

## Restoring a saved tab

[The startup benchmark](../scripts/check_remote_startup.py) opens 24 sessions. Another viewer opens a new tab in the last session and owns its 137-column grid. Saurus has saved the original tab in that session. The timer starts when the Mac helper subscribes and includes the connection handshake. We check every session's order, title, program and working directory, restore the saved display and type into it. The other viewer must retain its grid.

Each cell contains three runs in milliseconds. We alternated the earlier and updated helpers on the same server.

| Elapsed time from subscription | Earlier `e94f07c` | Updated `93fd719` | Median change |
| --- | ---: | ---: | ---: |
| Session list ready | 564, 535, 549 | 570, 551, 537 | 549 → 551 |
| First frame delivered | 824, 802, 828 | 570, 551, 537 | 824 → 551 |
| First character echoed | 956, 938, 963 | 700, 684, 668 | 956 → 684 |

The sidebar takes about the same time. The selected display now loads while the sidebar is being populated. Only the selected session requests display tickets. The [packaged Mac test](../scripts/check_remote_launch.py) also cuts the connection with 12 sessions open, creates a new active tab while the app is offline and checks that the next key still reaches the original tab.

## Switching during startup

The same benchmark opens four tabs, then switches to the first tab 300–310 ms after requesting the active terminal. The timer starts at the switch. The helper reads a previously prepared frame and sends a character to the remote PTY.

| Elapsed time from selection | Earlier `e94f07c` | Updated `93fd719` | Median change |
| --- | ---: | ---: | ---: |
| Frame delivered (ms) | 266.2, 257.2, 263.3 | 0.6, 0.6, 0.7 | 263.3 → 0.6 |
| First character echoed (ms) | 398.4, 386.4, 399.8 | 139.8, 134.4, 127.6 | 398.4 → 134.4 |
| Connections for three other tabs | 4, 4, 4 | 3, 3, 3 | 4 → 3 |

These times end at the helper. The sub-millisecond result measures delivery of a buffered frame. The key still travels to the server and back. Once the Mac requests read-ahead, the helper can use the startup tickets even if the first display is still connecting. Read-ahead is limited to 16 panes and eight concurrent opens. A different session, expired ticket or a pane that needs a fresh screen can require a new request.

## Native Mac checks

[RemoteTerminalTests.swift](../Tests/RemoteTerminalTests.swift) reads text from Ghostty viewports mounted in a hidden AppKit window. These are single runs with the `5d768dc` helper and 120 ms simulated round-trip delay. The first-visit test waits 750 ms after the initial echo before selecting the other tabs in sequence.

| Selection | Time to text in the viewport |
| --- | ---: |
| Initial tab on Rex Server | 350 ms |
| Three unvisited tabs on Rex Server | 46, 52, 129 ms |
| Four panes on Rex Server, then another session, then back | 353, 332, 10 ms |
| Four panes on Saurus Server, then another session, then back | 201, 174, 8 ms |

## Reproduce on macOS

Install Rex, build Saurus with `scripts/build.sh` and run `swift test`. Run these commands from the repository root. The tests use private sockets and disposable sessions.

```sh
python3 scripts/check_remote_startup.py
python3 scripts/check_remote_latency.py
python3 scripts/check_remote_launch.py --packaged --native
```

To compare two helpers, add `--baseline /path/to/previous/saurus` to the first command. The second command also holds back control replies and the display upgrade to check that neighboring tabs can start loading independently without acquiring the grid.
