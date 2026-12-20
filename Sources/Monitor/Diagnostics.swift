import Darwin
import Foundation

package struct Hop: Identifiable, Sendable {
  package let id: Int
  package let address: String
  package let ms: Double?

  init?(_ line: String) {
    let parts = line.split(whereSeparator: { $0.isWhitespace })
    guard parts.count >= 2, let number = Int(parts[0]) else { return nil }
    id = number
    address = parts[1] == "*" ? "No reply" : String(parts[1])
    if let index = parts.firstIndex(of: "ms"), index > 1 {
      ms = Double(parts[index - 1])
    } else {
      ms = nil
    }
  }
}

package struct Timing: Sendable {
  package let ms: Double
  package let detail: String
}

private func elapsed(_ start: UInt64) -> Double {
  Double(clock_gettime_nsec_np(CLOCK_MONOTONIC) - start) / 1e6
}

// Keep resolver and socket waits out of Swift's cooperative thread pool.
private func blocking<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
  let result = try await withCheckedThrowingContinuation {
    (continuation: CheckedContinuation<T, Error>) in
    DispatchQueue.global(qos: .utility).async {
      continuation.resume(with: Result { try work() })
    }
  }
  try Task.checkCancellation()
  return result
}

package enum Diagnostics {
  static func hostname(_ raw: String) throws -> String {
    let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.isEmpty else {
      throw Problem("Enter a hostname or IP address above to run a check.")
    }
    if value.contains("://") {
      guard let url = URLComponents(string: value),
        ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
        url.user == nil, url.password == nil, let host = url.host
      else { throw Problem("Enter a hostname or a web address without sign-in details.") }
      return try TargetHost.normalize(host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")))
    }
    return try TargetHost.normalize(value)
  }

  private static func resolve<T>(
    _ raw: String, port: UInt16, use: (UnsafeMutablePointer<addrinfo>, Double) throws -> T
  ) throws -> T {
    let host = try TargetHost.normalize(raw)
    var hints = addrinfo()
    hints.ai_socktype = SOCK_STREAM
    var list: UnsafeMutablePointer<addrinfo>?
    let start = clock_gettime_nsec_np(CLOCK_MONOTONIC)
    let code = getaddrinfo(host, String(port), &hints, &list)
    let ms = elapsed(start)
    guard code == 0, let list else { throw Problem(String(cString: gai_strerror(code))) }
    defer { freeaddrinfo(list) }
    return try use(list, ms)
  }

  private static func numeric(_ info: addrinfo) throws -> String {
    var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
    guard
      getnameinfo(
        info.ai_addr, info.ai_addrlen, &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0
    else {
      throw Problem("Unable to read the resolved address.")
    }
    return String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
  }

  package static func dns(_ host: String) async throws -> Timing {
    try await blocking {
      try resolve(host, port: 443) { list, ms in
        var addresses = [String]()
        var current: UnsafeMutablePointer<addrinfo>? = list
        while let node = current {
          let address = try numeric(node.pointee)
          if !addresses.contains(address) { addresses.append(address) }
          current = node.pointee.ai_next
        }
        return Timing(ms: ms, detail: addresses.joined(separator: " · "))
      }
    }
  }

  package static func tcp(_ host: String, port: UInt16) async throws -> Timing {
    guard port > 0 else { throw Problem("Choose a port from 1 to 65535.") }
    return try await blocking {
      try resolve(host, port: port) { list, _ in
        let info = list.pointee
        let destination = try numeric(info)
        let fd = socket(info.ai_family, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else { throw Problem(String(cString: strerror(errno))) }
        defer { close(fd) }
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw Problem("Could not configure TCP.") }
        let start = clock_gettime_nsec_np(CLOCK_MONOTONIC)
        if connect(fd, info.ai_addr, info.ai_addrlen) < 0 {
          guard errno == EINPROGRESS else { throw Problem(String(cString: strerror(errno))) }
          var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
          guard poll(&descriptor, 1, 5000) > 0 else { throw Problem("TCP connection timed out.") }
          var status: Int32 = 0
          var length = socklen_t(MemoryLayout<Int32>.size)
          guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &status, &length) == 0, status == 0 else {
            throw Problem(String(cString: strerror(status == 0 ? errno : status)))
          }
        }
        return Timing(ms: elapsed(start), detail: "\(destination) · Port \(port)")
      }
    }
  }

  package static func https(_ raw: String) async throws -> Timing {
    let host = try TargetHost.normalize(raw)
    let authority = host.contains(":") ? "[\(host)]" : host
    guard let url = URL(string: "https://\(authority)/") else {
      throw Problem("Invalid HTTPS address.")
    }
    var request = URLRequest(
      url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
    request.httpMethod = "HEAD"
    let session = URLSession(configuration: .ephemeral)
    defer { session.invalidateAndCancel() }
    let start = clock_gettime_nsec_np(CLOCK_MONOTONIC)
    let (_, response) = try await session.data(for: request, delegate: NoRedirect())
    guard let http = response as? HTTPURLResponse else { throw Problem("Missing HTTP response.") }
    return Timing(ms: elapsed(start), detail: "HTTP \(http.statusCode) · HEAD /")
  }

  package static func trace(_ host: String, onHop: @Sendable (Hop) async -> Void) async throws
    -> String
  {
    let destination = try await blocking {
      try resolve(host, port: 443) { list, _ in try numeric(list.pointee) }
    }
    let process = Process()
    process.executableURL = URL(
      fileURLWithPath: destination.contains(":") ? "/usr/sbin/traceroute6" : "/usr/sbin/traceroute")
    process.arguments = ["-n", "-q", "1", "-w", "1", "-m", "30", destination]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    return try await withTaskCancellationHandler {
      var last: Hop?
      var message = ""
      for try await line in pipe.fileHandleForReading.bytes.lines {
        try Task.checkCancellation()
        if let hop = Hop(line) {
          last = hop
          await onHop(hop)
        } else {
          message = line
        }
      }
      try Task.checkCancellation()
      guard let last else { throw Problem(message.isEmpty ? "Trace unavailable." : message) }
      return last.address == destination
        ? "Reached \(destination)" : "Destination not confirmed · \(destination)"
    } onCancel: {
      if process.isRunning { process.terminate() }
    }
  }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
}
