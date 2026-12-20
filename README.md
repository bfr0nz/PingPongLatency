# Ping Pong Latency

A native latency monitor for Apple silicon Macs running macOS 14 or later. Built with SwiftUI, Swift Charts, Darwin ICMP sockets and system SQLite. The package and release script target arm64 exclusively.

## Try it

Build with a native Swift 6 toolchain and the macOS SDK. From the repository root, run

```sh
swift test
Scripts/build.sh
open "dist/Ping Pong Latency.app"
```

The script creates an ad hoc signed app and `dist/PingPongLatency-arm64.zip`. For public distribution, sign with a Developer ID and notarize separately. No Node, Rust, third-party packages or administrator privileges are needed to run the app.

## Monitor a connection

- Press **⌘N** to add a hostname, IPv4 or IPv6 address. Try `127.0.0.1` for a local check. Choose an optional label and a 1, 2, 5 or 10 second interval. Use the sliders button to edit the label or interval.
- Select a target and choose 1, 5 or 15 minutes, or 1, 6 or 12 hours. Hover over the plot to inspect a displayed reading. Orange crosses indicate failed probes.
- Pause all targets with the toolbar button. Monitoring resumes on wake unless paused. Quit with **⌘Q**. Removing a target deletes its stored readings.
- Average and maximum use successful replies only. The loss percentage counts all failed checks, including DNS and socket errors. A host that filters ICMP may still be online. Local devices may require macOS Local Network permission.
- Failed probes and replies of at least 250 ms go to the macOS unified log under `com.pingpong.latency`. There are no desktop alerts.

## Implementation

Each target has an independent schedule and a reusable datagram socket. The resolver picks the first address with a usable route and refreshes it every minute. The one-second echo deadline excludes DNS time. A monotonic clock measures round trips. A random payload and sequence number distinguish replies from stale or unrelated packets.

A single actor owns the SQLite connection and rolling in-memory history. The original version 1 database at `~/Library/Application Support/com.pingpong.latency/latency.sqlite3` is reused. Back it up with the app closed before switching versions. Records older than 13 hours are pruned at startup and about every five minutes during monitoring.

Statistics use all readings in the selected window. Completed minutes have cached summaries. Only the selected graph receives plot data, with the peak and last failure per time bucket retained for long windows. Nearby probe completions share a display refresh.

The tests exercise loopback on IPv4 and IPv6, input validation, loss and latency arithmetic, long-window rendering data, legacy SQLite reads, persistence and deletion. Run `swift test` on Apple silicon. The GitHub Actions workflow also builds and archives the app.
