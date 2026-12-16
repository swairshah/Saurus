# Remote terminal performance

We ran Saurus on a Mac against Rex Server from Rex build 2435. Unless noted otherwise, a local relay added 60 ms of delay in each direction. The comparison measures changes in Saurus. Actual display time, bandwidth limits, loss, tailnet routing and the Rex Mac app are outside these measurements.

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

## Typing while switching panes

Two visible splits ran a raw terminal echo command on Rex Server. The [bridge test](../scripts/check_remote_latency.py) sends a focus request and one character together. For an alternate screen, it also asks the server to check which client controls the grid. Each result below is the median of six switches at 120 ms simulated round-trip delay, measured until the helper returned the character from the correct terminal.

| Screen | Before, `7a93903` | After, `361a42b` |
| --- | ---: | ---: |
| Shell | 263.5 ms | 132.5 ms |
| Alternate screen | 264.5 ms | 131.5 ms |

The helper keeps focus changes in order while sending keys addressed to a live pane. With all replies held back, a separate client verified that five characters typed across five switches had reached the correct PTYs. After the relay resumed, the final shared focus matched the Mac.

The [native Mac test](../Tests/RemoteTerminalTests.swift) sends ⌘], ⌘[ and ⌥⌘↑, each followed immediately by a letter. It checks the AppKit first responder before every letter and reads both Ghostty viewports. In one run, all three letters appeared within 158 ms of the first shortcut on Rex Server and 143 ms on Saurus Server. These figures measure Saurus on a local relay. Real network delay and display scanout can change the result.

The same test zooms the left pane, waits for the right terminal view to unmount, then sends ⌘] and a letter in the same event loop turn. The Mac holds the letter until the right view mounts. Both servers returned the letter in the right pane. An independent capture verified the contents of both terminals.

## Typing after dragging a divider

The [Mac drag test](../Tests/RemoteTerminalTests.swift) opens two Ghostty panes in a hidden 1,100 × 520 point AppKit window. It sends 24 mouse movements of seven points each, about 16 ms apart, and pastes a marker immediately after mouse-up. The relay adds 120 ms round-trip latency to a private Rex Server. Each measurement uses the same two PTYs for the entire drag.

| Measurement | Before, `75c58e0` | After, `718cd9d` |
| --- | ---: | ---: |
| Distance the left pane grew by mouse-up, in points | 21 | 168, 168, 168 |
| Time from release to marker in the Ghostty viewport, in ms | 3,903 | 127, 142, 134 |

The baseline is a single reproduction. The earlier build waited for the remote layout and sent each pane’s grid change only after the previous reply. The new build draws the divider locally, with at most one outstanding request per divider. The helper sends terminal sizes and keystrokes through the same ordered queue when the server advertises both actions. A server snapshot older than the resize reply can no longer move the divider backwards.

A separate [test with replies held back](../scripts/check_remote_latency.py) checks the two terminal widths and input from an independent connection. The native test also checks that each PTY matches its Ghostty view and that Balance Splits supersedes pending keyboard moves. These checks measure the Saurus client on this Mac, up to the text available in Ghostty. They exclude physical display scanout, real network loss and the Rex Mac client.

## Moving and resizing a floating pane

The [floating pane test](../scripts/check_floating.py) adds 180 ms of round-trip delay. It measures the terminal frame during the last drag event and again 55 ms after mouse-up. Before the fix, a move of 100 points right and 60 points down snapped back to its starting position at release. A resize from 480 × 253 to 540 × 283 points also reverted while the server was processing the request.

With the fix, each frame stayed in place at release on both Rex Server and Saurus Server. The test then moved the same terminal left and up using keyboard commands. An independent client checked the final position, size and pane ID.

## Reproduce on macOS

Install Rex, build Saurus with `scripts/build.sh` and run `swift test`. Run these commands from the repository root. The tests use private sockets and disposable sessions.

```sh
python3 scripts/check_remote_startup.py
python3 scripts/check_remote_latency.py
python3 scripts/check_pane_navigation.py --mac
python3 scripts/check_remote_launch.py --packaged --native
python3 scripts/check_floating.py
```

To compare two helpers, add `--baseline /path/to/previous/saurus` to the first command. The second command also holds back control replies and the display upgrade to check that neighboring tabs can start loading independently without acquiring the grid.
