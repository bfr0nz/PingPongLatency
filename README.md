# Ping Pong Latency

Track round-trip time and packet loss to a router, server or other network target. Choose the source and build instructions for your computer.

| Platform | Source branch | Build instructions |
| --- | --- | --- |
| **Windows** · Intel and AMD PCs | [`main`](https://github.com/bfr0nz/PingPongLatency/tree/main) | [Windows setup](https://github.com/bfr0nz/PingPongLatency/blob/main/README.md#windows-setup) |
| **macOS 14+** · Apple silicon (arm64) | [`macos-apple-silicon`](https://github.com/bfr0nz/PingPongLatency/tree/macos-apple-silicon) | [Mac setup](https://github.com/bfr0nz/PingPongLatency/blob/macos-apple-silicon/README.md#mac-setup) |

## Mac setup

This branch contains the native SwiftUI app for Apple silicon. It uses Swift Charts, Darwin ICMP sockets and system SQLite. The Mac version includes jitter, up to 90 days of history, session reports and on-demand diagnostics.

Build with a native Swift 6 toolchain and the macOS SDK. To start from a fresh checkout, run

```sh
git clone --branch macos-apple-silicon --single-branch https://github.com/bfr0nz/PingPongLatency.git PingPongLatency-mac
cd PingPongLatency-mac
swift test
Scripts/build.sh
open "dist/Ping Pong Latency.app"
```

The script creates an ad hoc signed app and `dist/PingPongLatency-arm64.zip`. For public distribution, sign with a Developer ID and notarize separately. No Node, Rust, third-party packages or administrator privileges are needed to run the app.

## Monitor a connection

- Press **⌘N** to add a hostname, IPv4 or IPv6 address. Try `127.0.0.1` for a local check. Choose an optional label and a 1, 2, 5 or 10 second interval. Use the sliders button to edit the label or interval.
- Select a target and choose 1, 5 or 15 minutes, 1, 6, 12 or 24 hours, or 7, 30 or 90 days. Hover over the plot to inspect a displayed reading. Orange crosses indicate failed probes.
- Pause all targets with the toolbar button. Monitoring resumes on wake unless paused. Quit with **⌘Q**. Removing a target deletes its stored readings.
- Average and maximum use successful replies only. The loss percentage counts all failed checks, including DNS and socket errors. A host that filters ICMP may still be online. Local devices may require macOS Local Network permission.
- Failed probes and replies of at least 250 ms go to the macOS unified log under `com.pingpong.latency`. There are no desktop alerts.

## Jitter and sessions

Jitter is the mean absolute difference between consecutive successful round-trip times. Loss and gaps longer than 15 seconds break a pair. A dash means there are no eligible pairs.

Choose **Start Session** on Monitor or Sessions. Each target can record independently. **End Session** saves the final report and leaves normal monitoring running. Sessions shows live and completed reports with elapsed time, probe and failure counts, average and maximum latency, jitter and loss. Reports are summaries, with no separate packet replay. They remain until the target is removed. An unfinished session resumes when the app reopens. Elapsed time includes pauses, sleep and time away from the app. No probes are counted during those gaps.

## Diagnostics

Select a target or enter an address directly on the Diagnostics tab. Press Return or Run. Pasted HTTP and HTTPS URLs supply only the hostname. Path and port are ignored. Use the TCP port field to choose a port. The check and results persist when switching tabs. Changing the selected target cancels the current check. Only the selected check runs, and only when you press **Run**.

- **Traceroute** runs macOS traceroute or traceroute6 once, with numeric output, one probe per hop, a one-second wait and a 30-hop limit. Bars compare round trips from the Mac. A missing response does not establish downstream loss. Stop terminates the trace.
- **DNS** times the system resolver, including cache hits. Use a hostname to measure resolution. Numeric addresses can resolve locally.
- **TCP** measures connection setup after DNS to the first resolved address and chosen port, default 443. The socket closes immediately. The connection deadline is five seconds.
- **HTTPS** times an ephemeral URLSession HEAD request to the root path through receipt of headers, including connection and TLS setup. Redirects are not followed. HTTP error codes also have a valid response time.

Stopping a DNS or TCP check discards the result while the pending system call finishes. Diagnostics do not contribute to monitoring statistics.

## Implementation

Each target has an independent schedule and a reusable datagram socket. The resolver picks the first address with a usable route and refreshes it every minute. The one-second echo deadline excludes DNS time. A monotonic clock measures round trips. A random payload and sequence number distinguish replies from stale or unrelated packets.

A single actor owns SQLite and the rolling cache. Version 1.1 upgrades the version 1 database at `~/Library/Application Support/com.pingpong.latency/latency.sqlite3` to schema 2. Back it up with the app closed before upgrading. The previous version cannot open schema 2.

The app keeps at least 12 hours of individual readings, then rolls completed hours into summaries in a transaction. The archive covers up to 90 days. Longer windows omit the oldest partial archived hour. Older history that previous versions discarded cannot be recovered. Counts, sums, jitter pairs, peaks and failures survive aggregation.

The sample insert statement is reused. Graphs use cached minute and hour summaries at longer ranges and retain peaks and failure markers per plot bucket. The app skips plot preparation outside Monitor and skips dashboard refreshes when macOS reports the app fully obscured. Monitoring continues while hidden.

## Tests

Run `swift test -c release` for local coverage, including IPv4 and IPv6 loopback traces, local TCP and resolver checks, session recovery, archive retention and the legacy database upgrade. Run `CHECK_HTTPS=1 swift test -c release` to include a live HTTPS request to example.com. The snapshotCost test times 200 chart-data preparations on 43,200 synthetic readings. It excludes UI rendering. [Scripts/macos-ci.yml.example](Scripts/macos-ci.yml.example) is an optional GitHub Actions template. Automatic Mac builds are not enabled.
