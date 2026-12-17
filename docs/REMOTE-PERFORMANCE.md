# Remote terminal performance

We ran Saurus on a Mac against Rex Server from Rex build 2435. Unless noted otherwise, a local relay added 60 ms of delay in each direction. The comparison measures changes in Saurus. Actual display time, bandwidth limits, loss, tailnet routing and the Rex Mac app are outside these measurements.

## Updating a busy sidebar

[The update comparison](../scripts/check_desktop_updates.py) opens 24 sessions, subscribes two readers to the same server and renames one pane at a time in different sessions. The first reader receives complete snapshots. The second receives changed rows and references to the remaining sessions. After each of 20 changes, the test compares session order, layout, pane metadata and Lua configuration. A third reader joins at the end with no cached state.

| Server | Full JSON bytes | Incremental JSON bytes | Reduction |
| --- | ---: | ---: | ---: |
| Saurus Server | 572,360 | 52,132 | 91% |
| Rex Server, Mac build 2440 | 526,190 | 48,317 | 91% |

These counts use compact JSON after a warm-up edit on local sockets. On Saurus Server the smaller messages travel from the server to the Mac. On Rex Server, Saurus assembles the smaller messages in the helper on the Mac. The Rex network protocol stays the same. The counts exclude initial snapshots, framing, unrelated events and screen drawing.

Every connection starts with complete data. A client can reference a session only from the previous update on the same subscription. Reordering keeps the new order, closing drops the old reference and Undo supplies a fresh row. Refresh Sessions requests a separate full view. It leaves the live subscription in place. An out-of-order change triggers a reconnect.

### Output from another session

During a [paced 512 KiB job](../scripts/check_session_traffic.py), Saurus Server sent 10,185 bytes to a Mac viewing another session before the change and 93 bytes afterward. Both active runs transferred more than 512 KiB. The 93-byte message tells the desktop that the hidden pane has unread output. The server keeps less than 8 KiB of changes per hidden pane and viewer. Larger bursts and intervening grid changes use a fresh screen on return. Sending input directly to a hidden pane re-enables short echoes for that viewer.

## Terminal output on a Saurus connection

The [traffic test](../scripts/check_session_traffic.py) sent the same 524,288 bytes through a private Saurus server with 20 ms of simulated round-trip delay. The test included colors, Unicode, NULs and arbitrary high bytes. It compared every byte at the Mac helper’s output. The relay counted 746,626 downstream bytes with the legacy subscription and 535,109 with binary output, a 28% reduction. The totals include control traffic and can vary with the output chunk sizes. They measure transferred bytes. Display latency over a real network still needs separate measurement.

In a separate run with the packaged Mac apps, a paced 512 KiB job in the visible tab sent 745,069 bytes from Saurus Server before the change and 535,076 after it. The same job sent 535,079 bytes from Rex Server to Rex Mac. The Saurus background notification stayed at 93 bytes.

The [Saurus bridge](../server/desktop_frames.go) requests version 1 of `terminal_frames` on `saurus.subscribe` only when Saurus Server advertises the option. Older helpers and servers keep JSON. Rex clients and servers continue to use the public terminal stream. The Mac still receives its usual JSON messages from the helper.

On an opted-in connection each binary message carries a one-byte kind, the 16 bytes of the block UUID and the original terminal bytes. Kind 1 means live output, 2 means a replacement screen and 3 means deferred output. These messages share the ordered queue with the layout updates. Other messages, including completion previews, keep their existing format.

## Reconnecting while the old socket is still open

[Display tests](../scripts/check_terminal_stream.py) replaced an active connection twice, including in the middle of a color escape sequence, while another client observed the same pane. Saurus waits for the old writer to report how much it sent. A matching byte position preserves the parser state and resumes at the next byte. A mismatch requires a fresh snapshot. [Concurrent claims](../server/data_resume_test.go) allow just one reconnect to use the key.

In [private Mac profiles](../scripts/check_session_traffic.py) with 40 ms of simulated round-trip delay, the relay cut the link to the app without sending EOF to the server. Rex Mac build 2443 recovered twice against each server with one new connection per interruption and under 1 KiB of traffic before the next echo. The Saurus bridge kept both panes responsive on Rex Server. When a byte had already been sent but never reached the client, the bridge restored the missing output from a new snapshot.

## Opening a terminal while the sidebar loads

On a fresh connection to Rex Server, the Mac can measure the selected terminal as soon as the server supplies the session layouts. Pane titles, programs, directories and agent status arrive in a second update. Onboarding and plugin views still wait for their setup data. A reconnect with a visible workspace keeps the existing sidebar while it refreshes.

[The startup benchmark](../scripts/check_remote_startup.py) compared `a3479e2` and `4cf3508` with the server bundled in Rex build 2443. Both ran on one Mac with 120 ms of simulated round-trip delay. Times below are medians in milliseconds. For the first row, the packaged app reopened a saved tab five times. An independent client checked ownership and cell dimensions, then verified a key in the intended shell. The other rows measure three alternating helper runs per build from subscription to receipt of the indicated data.

| Measurement | Earlier | Updated |
| --- | ---: | ---: |
| Packaged app, 24 sessions, saved tab measured on relaunch | 708 | 565 |
| Helper, 24 sessions, saved tab layout | 543 | 414 |
| Helper, 24 sessions, saved tab first frame | 668 | 543 |
| Helper, 24 sessions, saved tab first echo | 802 | 676 |
| Helper, 48 sessions, first frame without saved IDs | 792 | 542 |
| Helper, 48 sessions, first echo without saved IDs | 932 | 672 |

The first launch with a fresh profile took 821 ms and 709 ms respectively. On subsequent launches the earlier build took 691, 685, 720, 708 and 710 ms. The updated build took 545, 548, 577, 565 and 582 ms. The last two launches included sessions created, renamed and removed while the app was offline. These measurements exclude display rendering and do not compare the two Mac applications.

[The control test](../server/public_startup_test.go) withholds 96 replies for 32 panes, checks that a resize completes independently and returns the replies in reverse order before the next batch. [The split test](../scripts/check_remote_latency.py) opens both halves of a saved split, checks for duplicate connections and sends a key. [The launch test](../scripts/check_terminal_launch.py) opens a tab before the directory arrives and checks the resulting shell's working directory. The first agent report establishes the initial state so an already finished task stays quiet.

## Reopening a saved remote host

The [packaged app test](../scripts/check_remote_startup.py) launched each build six times with its own Mac profile and 24 sessions on Rex Server build 2440. Each launch restored a different saved tab. The timer started when the relay accepted the remote control connection and stopped when an independent client observed an owner and nonzero cell dimensions on that tab. The test then sent one key, checked the shell's output, compared the attached session IDs with the server's list and counted one control connection and one display connection.

| Time to the measured terminal grid in ms | Earlier `bf7358d` | Updated `2e51ac3` |
| --- | ---: | ---: |
| First launch with a fresh profile | 823 | 828 |
| Three relaunches | 806, 805, 803 | 688, 690, 684 |
| After removing, renaming and creating sessions while offline | 800, 805 | 687, 692 |
| Median of all five relaunches | 805 | 688 |

The Mac saves up to 128 session IDs for each of 16 recent hosts in its preferences. The lookup includes the local profile, host, directory source and resolved endpoint. No transcript, session label, working directory or recovery token is stored with these IDs. At the next launch the helper can request those layouts alongside the selected terminal. Rex's live reply determines which sessions still exist, their order and the contents of each layout.

## First connection to a large host

Without saved IDs, the first reply supplies the directory and selected session. When more than 32 layouts are missing, the helper now requests groups of up to 32 in parallel. Only the selected session requests display tickets. Missing or inconsistent entries fall back to individual attachments.

On one private Rex Server build 2440 with 48 sessions, we alternated the helpers three times per build. Elapsed times start with subscription and include the control handshake. The first echo is measured at the helper, before Ghostty displays the character.

| Elapsed time in ms | Earlier `bf7358d` | Updated `2e51ac3` |
| --- | ---: | ---: |
| Session list ready | 919, 920, 919 | 782, 782, 786 |
| First frame delivered | 924, 921, 920 | 784, 782, 787 |
| First character echoed | 1052, 1048, 1049 | 913, 909, 917 |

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

These times end at the helper. The sub-millisecond result measures delivery of a buffered frame. The key still travels to the server and back. Once the Mac requests read-ahead, the helper can use the startup tickets even if the first display is still connecting. These measurements used the earlier 16-pane limit. The [current limit](#new-output-in-unopened-tabs) is 64 panes with eight concurrent opens. A different session, expired ticket or a pane that needs a fresh screen can require a new request.

## Starting a new shell

The [launch test](../scripts/check_remote_launch.py) reads `stty size` from the first line of a disposable `.zshenv`. With a 120 ms simulated round trip to Rex Server build 2449, the previous Mac client started all seven shells at 80 columns by 24 rows, then resized them. A program that draws during startup could wrap text at the wrong width.

The client now sends the measured cell pixels, proposed pane geometry and current colors with the launch request. With the same window and font, Rex and Saurus both started a full tab at 152 columns by 43 rows, a right split at 74 by 43 and a floating pane at 82 by 24. Each of the seven startup grids matched that pane's first owned grid. This also passed with Saurus Server. When there is no matching renderer measurement, the client omits the initial size and sends the actual dimensions when the surface mounts.

The [server check](../scripts/check_terminal_stream.py) starts a program before attaching a viewer. At 109 columns and 31 rows with 14 by 28 pixel cells, both servers reported 1,526 by 868 pixels through the terminal driver. Both returned identical foreground, background, cursor, palette, scheme, cell and grid replies. Changing only the font metrics also updates [the kernel dimensions](../server/layout_input_test.go).

For a newly focused shell, the helper can request the layout and terminal ticket as soon as the server supplies the pane ID. Other status updates still use the 16 ms batching window. The table shows median milliseconds from requesting the shell to receiving the echo of the first input, with three runs per action on the same private Rex server and 120 ms relay.

| Action | With batching | Immediate refresh |
| --- | ---: | ---: |
| New tab | 424 | 401 |
| Split | 422 | 404 |
| New session | 423 | 406 |

These measurements end at the helper. The native test below checks text in a Ghostty viewport separately. Neither test measures a physical network or display scanout.

## Native Mac checks

[RemoteTerminalTests.swift](../Tests/RemoteTerminalTests.swift) reads text from Ghostty viewports mounted in a hidden AppKit window. These are single runs with the `5d768dc` helper and 120 ms simulated round-trip delay. The first-visit test waits 750 ms after the initial echo before selecting the other tabs in sequence.

| Selection | Time to text in the viewport |
| --- | ---: |
| Initial tab on Rex Server | 350 ms |
| Three unvisited tabs on Rex Server | 46, 52, 129 ms |
| Four panes on Rex Server, then another session, then back | 353, 332, 10 ms |
| Four panes on Saurus Server, then another session, then back | 201, 174, 8 ms |

## Switching to a session with long scrollback

The [history test](../scripts/check_remote_history.py) prints numbered rows, then waits for input and echoes it. The Mac helper delivers the initial history in a single line of JSON. The reader used to search the entire accumulated line for a newline after every pipe read. It now scans each incoming fragment once.

These are the ranges in milliseconds from requesting a terminal to receiving its encoded history in a Swift test on a local socket. Each row covers two earlier runs and three runs with the new reader. This measures delivery to the Mac app before Ghostty draws the screen.

| Server | Rows | Encoded bytes | Before | After |
| --- | ---: | ---: | ---: | ---: |
| Rex Server, Mac build 2440 | 8,000 | 778,788 | 194–195 | 9–10 |
| Rex Server, Mac build 2440 | 20,000 | 1,946,788 | 1,141–1,142 | 19–20 |
| Saurus Server | 8,000 | 778,788 | 191 | 5–7 |
| Saurus Server | 20,000 | 1,946,788 | 1,135–1,136 | 13–14 |

### Packaged Mac apps

Separate runs used private copies of each Mac app with Rex Server build 2440 on local sockets, first without delay and then with a simulated 120 ms round trip. In each run the app switched to three previously unopened sessions with 20,000 lines each. The test sent a scripted key 55 ms after the relay saw the first 100 KiB from the server for each switch. The relay counts bytes before adding the return delay. Both the command to the app and the resulting key to the shell travel through the relay. Each terminal recorded just its own key, exactly once. The initial terminal received none.

| Median of three switches in ms | Selection to 100 KiB | Key to shell | Selection to 100 KiB at 120 ms RTT | Key to shell at 120 ms RTT |
| --- | ---: | ---: | ---: | ---: |
| Saurus `3692b37` | 61.4 | 407.1 | 324.7 | 552.9 |
| Saurus with the new reader `e2fd892` | 59.4 | 0.8 | 319.2 | 128.5 |
| Saurus with single-pane scheduling `ea123dc` | 60.4 | 0.8 | 314.9 | 130.6 |
| Rex | 8.1 | 1.1 | 401.8 | 131.9 |

The largest improvement was in typing during a transfer. Saurus still took longer to start receiving data on the local socket. With the simulated delay, Saurus reached 100 KiB sooner than Rex in these runs. A single pane now checks its measured size against the Ghostty parser on the next main queue turn. Skipping the 16 ms timer for collecting split panes had little effect on these measurements.

The [Ghostty viewport check](../Tests/RemoteTerminalTests.swift) uses a hidden native Mac window on a separate 120 ms relay. For 20,000 lines, the last prompt appeared in the viewport text 369 ms after selection on Rex Server and 227 ms on Saurus Server. The test then pasted `next` and saw exactly one echo at 496 ms and 368 ms from selection, respectively. These checks exclude physical keyboard, display and real network latency.

### Reading history during window layout

Rex started transferring history before its window finished sizing the new terminal. Saurus waited for AppKit to lay out the pane and Ghostty to confirm the grid. Opening a socket earlier still left the sender waiting for buffer space after roughly 64 KiB on this Mac.

The local Rex adapter now starts reading a selected single-pane terminal while the window lays it out. It stops at the end of the snapshot or after the message that crosses 4 MiB. The normal reader continues at the same record, including any live bytes at the end of a message. Selection alone cannot resize the PTY or take it from another viewer. A different selection cancels the pending connection. Split panes, parked tabs and direct HTTP and HTTPS connections keep their existing paths.

If the measurement arrives before the ticket, the adapter waits for the grid and ownership replies before requesting a snapshot. This matters on forwarded sockets. With another viewer on a 143×36 grid and a 170 ms simulated round trip, requesting the snapshot too early took 815 ms to show a 106×34 full-screen program. Waiting for the new grid took 609 and 630 ms in two runs, with the header, scrolling region and cursor intact.

The updated [packaged comparison](../scripts/check_remote_history.py) timestamps both thresholds at the relay and uses the same 20,000-line job and 55 ms key delay as above. Each row reports the median of three switches in milliseconds. The earlier comparison polled for the first threshold every millisecond.

| Client on Rex Server build 2440 | Added RTT | First 100 KiB | First MiB | Key to shell |
| --- | ---: | ---: | ---: | ---: |
| Saurus `ea123dc` | 0 | 57.4 | 61.1 | 0.8 |
| Saurus `c6b0509` | 0 | 5.8 | 14.0 | 0.9 |
| Rex | 0 | 8.7 | 14.0 | 1.2 |
| Saurus `ea123dc` | 120 | 329.2 | 329.5 | 134.6 |
| Saurus `c6b0509` | 120 | 312.5 | 312.8 | 129.4 |
| Rex | 120 | 383.7 | 384.0 | 126.6 |

Transferring history faster had a smaller effect on the time until the prompt appeared. The [native view test](../Tests/RemoteTerminalTests.swift) alternated helpers on a local Rex socket. Each case used a fresh session. The table shows median time from selection to visible text in Ghostty and to the subsequent echo, in milliseconds over three trials. The test samples the viewport every 5 ms, so the difference when switching from a running terminal is too small to establish a visible speedup. This test does not measure Rex’s renderer or physical display latency.

| Saurus helper | First prompt | First echo | Prompt after switching | Echo after switching |
| --- | ---: | ---: | ---: | ---: |
| `ea123dc` | 115.6 | 122.3 | 69.2 | 75.8 |
| `c6b0509` | 102.6 | 109.2 | 66.0 | 73.8 |

The [switch-away check](../scripts/check_remote_history.py) reads over a MiB from each of two new terminals before submitting a size. It verifies that the first connection closes, neither PTY changes size or owner during preparation, and the second connection carries the history, a character written during layout and a later key in order without duplicates. The [Go tests](../server/public_selection_test.go) also split a record across the read-ahead limit, check byte offsets for reconnects and hold a shared full-screen claim open.

## Typing on the first visit to a session

The [first input test](../scripts/check_cold_input.py) switches to an existing session whose terminals have never been displayed by this client. It sends three characters to each pane while the display connections open. Each remote process records the time and terminal dimensions as it reads each character, then echoes it. Both processes and the helper run on the same Mac, using a common clock and a relay with a 120 ms round trip to Rex Server build 2440.

The table shows medians in milliseconds over three alternating runs per build. Time starts with the request to display the measured panes. The single-pane case keeps the previous session’s grid. The split case releases it.

| What arrived | Earlier `6897187` | Updated `98664d8` |
| --- | ---: | ---: |
| First key at the single terminal | 194 | 66 |
| All three characters back at the helper | 258 | 261 |
| First key at both split terminals | 317 | 63 |
| All six characters back at the helper | 381 | 257 |

The helper now sends the new terminal sizes and ownership requests before the keys, without waiting for replies. It can release the previous grid in the same batch. Holding all server replies confirmed that both panes received the right text in order at their measured sizes. The display still needs a ticket and an authenticated connection. For one pane the earlier input made little difference to when the echo appeared at the helper.

In a separate packaged Saurus run, the test selected each of four previously unopened sessions on a saved host and sent a scripted key 70 ms after selection returned. The time from the key command to the remote read was 192, 173, 177 and 168 ms before the change and 63, 62, 64 and 63 ms after it. This excludes physical keyboard and display latency. An isolated Rex Mac client also delivered each key once to the intended terminal. Its automation commands went through the delayed primary connection, so the timings are not directly comparable.

### Selecting a session while it redraws

The [redraw test](../scripts/check_cold_input.py) runs five full-screen programs on a private Rex Server. Each updates a frame counter every 40 ms while waiting for input. Starting in one session, a separate client selects each of the other four sessions, sends a key 20 ms later, then repeats the sequence. Both the app’s control connection and its terminal streams use the same delay.

These are median milliseconds from issuing `session.select` to the process reading its key, over four selections per column. The measurements include the 20 ms pause and the server’s automation queue. They exclude physical keyboard and screen latency.

| Mac app | First visit, local | Return, local | First visit, 120 ms RTT | Return, 120 ms RTT |
| --- | ---: | ---: | ---: | ---: |
| Saurus `1a67a9a` | 53 | 36 | 310 | 255 |
| Saurus `338e181` | 46 | 35 | 290 | 261 |
| Rex build 2443 | 32 | 32 | 263 | 262 |

On first visits Rex delivered each key on the provisional 80×24 grid. Saurus delivered every key on the measured grid. Both apps sent the expected text exactly once to each process and left the starting terminal untouched. The test also checked the server’s captured prompt and frame counter.

Saurus can now send the measured size to Rex while Ghostty finishes resizing a newly selected terminal. It holds the initial screen and live output in order until the parser matches the view. A [regression test](../Tests/SurfaceTests.swift) checks a second resize during that interval and verifies that a replacement pane never receives the old screen. Split panes continue to mount together.

## Typing through a truecolor redraw

The [Mac test](../Tests/RemoteRedrawTests.swift) sends native key events to a Ghostty pane in a hidden AppKit window. A [raw terminal program](../scripts/check_redraw_echo.py) redraws 3,069 cells for every input byte, then writes the accumulated keys at the top of the screen. Each update contains about 62 KB of truecolor and indexed text, including combined foreground and background colors. The test checks all 31 rows, the prompt and the exact input log.

We ran optimized Saurus builds with 120 ms of simulated round-trip delay. The timer starts with the first key and ends when the complete echo appears in Ghostty's viewport text, sampled every 2 ms. Each value is a median from three runs per build and server, with six individual keys and one burst of 12 keys per run. Rex Server came from Mac build 2443.

| Server | Force Theme Palette for Text | Single key before (ms) | After (ms) | 12 keys before (ms) | After (ms) |
| --- | --- | ---: | ---: | ---: | ---: |
| Rex Server | Off | 137 | 136 | 147 | 146 |
| Rex Server | On | 141 | 134 | 203 | 152 |
| Saurus Server | Off | 136.5 | 135 | 147 | 147 |
| Saurus Server | On | 139 | 134 | 207 | 149 |

With the setting on, the previous build (`a90ca48`) converted every color code into strings on the main thread. Saurus (`0d919ac`) now reads the parameters directly from the incoming bytes. When the setting is off, it passes complete color codes straight to Ghostty. A [fragmentation test](../Tests/DisplayTests.swift) checks partial commands, mixed attributes, missing values and invalid color channels.

The [packaged app comparison](../scripts/check_redraw_echo.py) times scripted input separately. A controller requests a scripted key through the same delayed connection and the program records when it reads that key. Across the two apps, two servers and both color settings, the medians for 12 individual keys ranged from 130.2 to 134.2 ms. All keys arrived once and in order.

### Saurus Dev

`swift run` optimizes the [terminal byte scanner and palette mapper](../Sources/TerminalStream/DisplayStream.swift) as a small SwiftPM target. AppKit, SwiftUI, input handling and the connection code keep their debug settings. Stepping through the scanner itself can skip instructions or hide intermediate values in the debugger.

With **Force Theme Palette for Text** on, the same test in the debug configuration gave the following median times. Each column uses three runs per server, with no concurrent builds.

| Server | Single key before (ms) | After (ms) | 12 keys before (ms) | After (ms) |
| --- | ---: | ---: | ---: | ---: |
| Rex Server | 157 | 137 | 412 | 152 |
| Saurus Server | 158 | 135 | 407 | 156 |

With default colors, the median burst changed from 147 to 146 ms on Rex Server and from 145 to 151 ms on Saurus Server. Load on this Mac can affect the results. One additional forced-color burst on Saurus Server took 276 ms while compiling a separate app from the source archive.

These timings exclude the physical keyboard, display refresh and real network congestion. The packaged check ends at the terminal program, so it cannot compare how quickly the two apps draw those cells on screen.

## Switching tabs while another client controls the shell

The [tab comparison](../scripts/check_tab_handoff.py) ran Rex build 2441 and Saurus against private copies of both servers on one Mac. A second viewer took control at 141×43 before each selection. In the original Saurus build, the shell still saw 141×43 when it read the next key. After the fix, both apps used 167×48 for the single pane and 81×48 for each pane of a two-way split in the test window. The dimensions depend on the window and font.

Restoring a window and selecting the same shell tab again both left control with the other viewer. Switching tabs took control of the visible panes once the app had measured their size. The test checked hidden panes too. Rex received each key after the ownership check. Saurus received it immediately after the selection command, both locally and on a saved host with a simulated 120 ms round trip. The test logged all ten keys in the expected terminals in each configuration.

A retained Ghostty view can already have a valid size when AppKit puts it back in the window. Saurus now delivers queued input when the view reattaches, even if there is no new resize callback. The [rapid switching test](../scripts/check_cold_input.py) also holds back replies during three successive returns to terminals that a second viewer has resized. In four runs of the packaged helper with 120 ms simulated round-trip delay, the remote processes read all 12 keys once at the correct size, 61–71 ms after dispatch. Replies were still paused when the processes read the keys. The last echo reached the helper in 322–400 ms including the wait for replies.

The [full-screen comparison](../scripts/check_shared_handoff.py) also checked five returns to a running program on a private Rex Server with 60 ms simulated round-trip delay. Previously a stale ownership reply could cause Saurus to reopen a display that had already resized. One such return transferred 5,462 bytes. Across three runs after the fix, Saurus kept the original connections on all 15 returns. Unchanged dimensions required zero display bytes. In the final side-by-side run, each 11-column change transferred 165 bytes in each app. These counts cover incoming terminal data only. They exclude control traffic and do not measure the time until pixels appear on screen.

## Typing when returning to a full-screen session

The [native Mac test](../Tests/RemoteTerminalTests.swift) alternates between two existing sessions running on the alternate screen, the terminal mode used by many editors and coding agents. It types a different character on each return, in the same event loop turn as the selection. The test checks the text in the original Ghostty view and the [test driver](../scripts/check_cold_input.py) verifies what each remote process read.

Each row lists four returns in milliseconds. A local relay added 120 ms of round-trip delay to Rex Server build 2440. The first two rows come from one bridge test. The third comes from a separate run in a hidden AppKit window.

| From selection to | Earlier `0bd5402` | Updated `62d29cd` |
| --- | --- | --- |
| Key read by the remote process | 314, 319, 318, 317 | 62, 64, 63, 65 |
| Echo received by the helper | 378, 382, 381, 380 | 250, 254, 249, 255 |
| Echo in the Ghostty viewport | 383, 385, 389, 391 | 255, 259, 260, 259 |

The Mac first requests the retained pane’s display and then activates it for keyboard input. Previously that second request held up the key until the display reconnected. Now an addressed key can travel while activation waits for the same pane and session. A change in the pane set or a new measurement still preserves the order of operations. The viewport measurements exclude physical display scanout.

In the packaged Mac app, the test also returned to four sessions on the primary screen. It issued `pane.send_key` immediately after `session.select`. From the key command to receipt by the remote process, the earlier build took 311, 315, 321 and 319 ms. The updated build took 92, 95, 97 and 94 ms. Each session retained the two characters typed on its first and second visits in order.

## Typing during rapid session switches

The [switching test](../scripts/check_cold_input.py) visits four full-screen terminals on Rex Server build 2440. It then switches sessions every 60 ms, typing one character in each of three sessions. The relay adds 120 ms of round-trip delay. Each row shows the median of three alternating runs in milliseconds.

| From the third key to | Saurus `e1f8333` | Saurus `18b5eb1` |
| --- | ---: | ---: |
| Remote process reading the key | 783 | 63 |
| Helper receiving the final echo | 993 | 267 |

In a separate [native Mac run](../Tests/RemoteTerminalTests.swift), four switches alternated between two retained Ghostty views. The final echo reached the viewport in 280 ms, down from 1,284 ms. The test checked the exact sequence of characters in each terminal. This measures the contents of a hidden window and excludes display scanout.

The old helper waited for every display to reconnect, even after the user had switched away. Saurus now cancels obsolete display requests while keeping the terminal and its size reservation. A matching first resize marker can confirm the pending activation. If a second client took control, Saurus checks ownership again. The test covers a peer taking the same grid and a wider grid, and checks that both return to the original size.

### Scripted switches in the Mac apps

For a direct comparison, both Mac apps used Rex Server build 2440 as their primary server through the same delayed relay. An independent client sent three `session.select` calls 60 ms apart, each followed by `pane.send_key` after 20 ms. The table shows median time in milliseconds from issuing each key command to the remote process reading it, over three runs per build.

| Client | First key | Second key | Third key |
| --- | ---: | ---: | ---: |
| Saurus with helper `e1f8333` | 637 | 1,359 | 2,080 |
| Saurus with helper `18b5eb1` | 241 | 440 | 634 |
| Rex build 2440 | 239 | 431 | 626 |

The server queues successive scripted actions until the app replies. Saurus now acknowledges the action while the display reconnects and sends scripted keys through the ordered terminal input queue on servers that offer it. Each terminal received its expected key once at the measured size. The starting terminal received none. These times include the automation queue. Direct typing and visible echo have different timings.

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

## Closing sibling tabs

[Close Other Tabs](../scripts/check_remote_tab_close.py) kept the second of eight terminals open in a hidden Mac window. Both packaged clients used Rex Server build 2441 through a relay with 120 ms of round-trip delay. Each trial started when an independent client sent the action and ended when an observer saw only the selected tab on the server. The observer polled at roughly 8 ms intervals. The measurements exclude the final macOS redraw.

| Mac client | Three trials in ms | Median in ms |
| --- | --- | --- |
| Saurus before pipelining | 907, 1465, 1558 | 1465 |
| Saurus with helper `0dec755` | 131, 127, 133 | 131 |
| Rex build 2441 | 133, 136, 129 | 133 |

Previously, every tab waited for the preceding server reply. Saurus now sends adjacent closes in order on one connection. An undo or a final close that might remove the session waits for the preceding replies. After each trial, seven separate undo actions restored the tabs in reverse close order with their original process IDs. The small difference between the updated Saurus and Rex medians is below the polling interval.

## New output in unopened tabs

We opened a session of quiet terminals on a private Rex Server from Mac build 2441. In a 24-tab session, Rex opened 24 data streams. Saurus previously opened 17, leaving seven tabs where a fresh write could go unnoticed. Even on an open preview stream, Saurus buffered new bytes without telling the close confirmation about them.

In the [64-tab test](../scripts/check_session_traffic.py), both Mac clients opened 64 streams. A single write in the last tab reached each client. **Close Other Tabs** left all 64 tabs in place, and neither client requested a grid for the hidden terminal. A [separate check](../scripts/check_last_tab.py) confirmed that preexisting history alone leaves a tab eligible for immediate closure on both servers.

The helper reports one pane ID on the first live write. Snapshot contents and resize markers do not count. Saurus Server can send that notice directly without a data stream. On Rex Server, up to 64 read-ahead panes share 80 MiB for retained snapshot and output buffers per connection. If there is no room for another snapshot, the helper can still watch for the first write and fetch a fresh screen when selected. These limits exclude active views and transient network buffers.

## Typing immediately after Undo Close

The [reopen test](../scripts/check_reopen_input.py) used two tabs on Rex Server build 2441 with 120 ms of simulated round-trip delay. It sent `s` to the second tab, closed it, then sent `a` to the first. As soon as the Mac app acknowledged Undo Close, the test sent `b`. After restoration it sent `c`. Each terminal logged its input independently.

| Mac app | First tab | Reopened tab |
| --- | --- | --- |
| Rex build 2441 | `a` | `sbc` |
| Saurus at `2411828`, primary or saved host | `ab` | `sc` |
| Saurus with the fix, primary or saved host | `a` | `sbc` |

The earlier Saurus build accepted `b` while the first tab still had focus. Saurus now waits for the server to identify the restored pane and for Ghostty to attach its view. A later manual selection cancels the pending input. The test checks where the bytes arrived and whether the original process survived. It does not measure when the display showed the echo.

### Undo on two Rex Server versions

Before the fix, the same test against API 31 timed out waiting for the original process. API 31 accepts a request containing `undoable_for_secs` but ignores the timer. Saurus now sends `undoable` through API 32 and uses seconds from API 33 onward. Rex for Mac build 2446 made this switch when an isolated test server advertised revision 33.

The bridge previously waited for the restored layout before requesting the terminal title, process and status. It then requested a display ticket twice when the preview and foreground paths raced. After the server confirms Undo, Saurus now requests those details, the layout and the ticket together. The latest layout determines which panes can use the results. The bridge discards tickets for panes that moved or disappeared and keeps the original stream recovery path when Undo arrives before the close appears in the layout.

The table shows medians in milliseconds from requesting Undo Close to the restored process reading the next key. Each client closed and restored the same tab five times with a simulated 120 ms round trip. The neighboring terminal received only the five `a` keys. The restored process kept its ID and received `s` followed by five `bc` pairs.

| Rex Server API | Rex 2446, primary | Saurus `3cf0ceb`, primary | Saurus `dc2d9fa`, primary | Saurus `3cf0ceb`, saved host | Saurus `dc2d9fa`, saved host |
| --- | ---: | ---: | ---: | ---: | ---: |
| 31 | 539 | 587 | 457 | 533 | 392 |
| 41 | 536 | 579 | 456 | 530 | 396 |

The primary connection carries the test driver's action requests over the delayed socket. Saved hosts use a local server for those requests. Compare each connection with the same column for the earlier build. These timings include scripted control traffic, so they cannot predict physical keyboard latency.

The [AppKit check](../Tests/ReopenInputTests.swift) also reads the Ghostty viewport after sending keys during Undo. It waits for the final echoed character and for both displays on a split tab. The same Swift test ran once per helper and server. The numbers below include the wait for view attachment, polled at 12 ms intervals. They measure text in the viewport before screen compositing.

| Rex Server API | Helper | Tab | Session across hosts | Single pane | Two-pane tab |
| --- | --- | ---: | ---: | ---: | ---: |
| 31 | `3cf0ceb` | 858 | 1252 | 969 | 1228 |
| 31 | `dc2d9fa` | 600 | 999 | 557 | 975 |
| 41 | `3cf0ceb` | 846 | 1368 | 852 | 1100 |
| 41 | `dc2d9fa` | 590 | 1015 | 568 | 874 |

Session changes and split tabs still have more variable timing. A second client kept the original terminal dimensions, ownership and echo through an immediate close and restore. Run `python3 scripts/check_remote_undo.py` for that check. The reopen test accepts `--baseline /path/to/earlier/saurus` for a native helper comparison and `--rex-server /path/to/rex` to run an older server with the current CLI.

## Moving a selected group of tabs

[The Mac workspace test](../scripts/check_remote_tab_moves.py) selected seven adjacent tabs out of nine, moved them in both directions, transferred them into a second session between two live terminals and moved them back. It then issued two opposite shortcuts without waiting for the first reply. The Mac immediately showed each new order. The measurements below include the wait for the server to confirm the layout, with 120 ms of simulated round-trip delay.

| Saurus helper and server | Backward | Forward | Transfer | Return | Two consecutive shortcuts |
| --- | ---: | ---: | ---: | ---: | ---: |
| Previous helper on Rex Server 2441 | 1,354 ms | 1,336 ms | 1,759 ms | 1,499 ms | 2,385 ms |
| Updated helper on Rex Server 2441 | 301 ms | 279 ms | 425 ms | 420 ms | 422 ms |
| Updated helper on Saurus Server | 143 ms | 142 ms | 144 ms | 149 ms | 143 ms |

These are single runs of the same Mac client with different helpers. The check polls the workspace every 10 ms. It verifies the focused pane after each move, keeps the group selected within a session and checks all eleven original terminal processes from a separate client at the end. The earlier Mac client could discard the selection when part of a move arrived. The new client preserves only the requested order while accepting new titles and pane data. A change in tab membership cancels that preview.

The helper sends compatible requests in order without waiting for each reply. A second run moved 35 tabs across the helper’s 32-request limit. On Rex Server the two reorders took 417 and 436 ms, and the two transfers took 692 and 677 ms. Both servers kept all 39 original processes. The server still processes one request per tab. Disconnecting partway through a move can leave only some tabs transferred.

## Typing during Quick Look

On a private Rex Server with 120 ms of simulated round-trip latency, we requested 12 directory listings and immediately sent a key to a terminal running `cat`. Echo took 1.838 s when the bridge waited for each reply in turn and 0.139 s when it sent the bounded reads together. These are single runs. The [test](../scripts/check_remote_latency.py) also checks the reply for each folder, including one missing folder, and the byte count for the key.

## Copy Mode on older Rex servers

The [Mac test](../scripts/check_copy.py) used private servers on one Mac with 120 ms of simulated round-trip latency. Each terminal printed 16,000 numbered lines, a wrapped italic line, a blank row and a truecolor prompt. In the dense case each of five wide characters per line had a different RGB color. The test opened Copy Mode, jumped to the oldest output, verified colors at both ends and selected the line labeled `styled-08000` in the middle. The times below run from that last jump until the expected color was available in the view model. The test polled every 15 ms. Each cell is one run of `f500525` and excludes screen compositing.

| Server | Normal history | Dense history |
| --- | ---: | ---: |
| Saurus API 41 | 151 ms | 161 ms |
| Rex API 41 | 149 ms | 150 ms |
| Rex API 31 | 167 ms | 672 ms |

API 31 returned 121 rows for a three-row request. This previously left the live prompt unstyled. The client now counts complete rows in the saved capture, preserving blank lines. It can reuse the same capture for subsequent jumps. A read keeps a sliding window and a suffix, each capped at 512 KiB. Dense pages may require multiple round trips. An individual read stops after ten continuation requests. Changed text or a failed capture can leave the selection in plain text. Expired captures can be requested again. Closing Copy Mode releases the history and a disconnect invalidates server references.

The first working implementation (`2c98a83`) needed 965 ms to reach the middle on API 31 in the normal case. Saurus now reuses a saved capture and [scans its rows](../Sources/TerminalStream/VTRegion.swift) in the optimized terminal module, including in Saurus Dev. Control traffic on API 31 fell from 2,273,415 bytes to 852,123 bytes for the full normal test, including connection setup. The later test also checked wrapping and two additional jumps. These are downstream counts from the test proxy and exclude the terminal data channel.

## Reproduce on macOS

Install Rex, build Saurus with `scripts/build.sh` and run `swift test`. Run these commands from the repository root. The tests use private sockets and disposable sessions.

```sh
python3 scripts/check_remote_startup.py --large --packaged
python3 scripts/check_copy.py
python3 scripts/check_remote_latency.py
python3 scripts/check_remote_history.py
python3 scripts/check_remote_history.py --local-view --repeat 3
python3 scripts/check_remote_history.py --desktop
python3 scripts/check_remote_history.py --desktop --rtt-ms 120
python3 scripts/check_cold_input.py --packaged --reference --native
python3 scripts/check_cold_input.py --redraw --reference
python3 scripts/check_tab_handoff.py
python3 scripts/check_shared_handoff.py --desktop
python3 scripts/check_pane_navigation.py --mac
python3 scripts/check_remote_launch.py --packaged --native
python3 scripts/check_remote_tab_close.py --reference
python3 scripts/check_last_tab.py --reference
python3 scripts/check_session_traffic.py --large --reference
python3 scripts/check_reopen_input.py --reference --trials 5
python3 scripts/check_remote_tab_moves.py
python3 scripts/check_remote_tab_moves.py --large
python3 scripts/check_floating.py
```

For the truecolor comparison, build the optimized test bundle before running the measurement. Use `python3 scripts/check_redraw_echo.py -c debug` after an ordinary `swift test` for a separate debug run.

```sh
swift test -c release --filter 'mixedColorsInRedraw|foregroundOnly|fragmentedVT|redrawAcrossPacketBoundaries'
python3 scripts/check_redraw_echo.py --packaged
```

To compare two helpers, add `--baseline /path/to/previous/saurus` to `check_remote_startup.py`, `check_cold_input.py`, `check_remote_tab_moves.py` or `check_remote_history.py --local-view`. The packaged tests use the app built in `dist`. Rebuild the app at each revision to compare those runs. The remote latency test also holds back control replies and the display upgrade to check that neighboring tabs can start loading independently without acquiring the grid.
