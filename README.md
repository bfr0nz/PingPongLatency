# Ping Pong Latency

Track round-trip time and packet loss to a router, server or other network target. Choose the source and build instructions for your computer.

| Platform | Source branch | Build instructions |
| --- | --- | --- |
| **Windows** · Intel and AMD x64 PCs | [`main`](https://github.com/bfr0nz/PingPongLatency/tree/main) | [Windows setup](https://github.com/bfr0nz/PingPongLatency/blob/main/README.md#windows-setup) |
| **macOS 14+** · Apple silicon (arm64) | [`macos-apple-silicon`](https://github.com/bfr0nz/PingPongLatency/tree/macos-apple-silicon) | [Mac setup](https://github.com/bfr0nz/PingPongLatency/blob/macos-apple-silicon/README.md#mac-setup) |

## Windows setup

The Windows x64 app uses Rust and Tauri with a React interface, WebView2 and a local SQLite database. The [Apple silicon app](https://github.com/bfr0nz/PingPongLatency/tree/macos-apple-silicon) has its own codebase and feature set. Use that branch for Mac development, including packaging.

On a 64-bit Intel or AMD PC, install Git, Node.js 22, pnpm 11.7.0, stable Rust with the MSVC toolchain, Visual Studio Build Tools with **Desktop development with C++**, and the WebView2 Runtime. In PowerShell, run

```powershell
git clone --branch main --single-branch https://github.com/bfr0nz/PingPongLatency.git PingPongLatency-windows
cd PingPongLatency-windows
pnpm install --frozen-lockfile
pnpm tauri:dev
```

To build locally, stop the development server and run

```powershell
pnpm tauri:build
```

## Monitoring on Windows

- Add a hostname or IP address and an optional label. Try `127.0.0.1` for a local check.
- Choose a 1, 2, 5 or 10 second interval per target.
- View current, average and maximum latency and packet loss over 1, 5 or 15 minutes or 1, 6 or 12 hours.
- High latency and failed probes are logged without desktop notifications. Removing a target deletes its saved samples.
