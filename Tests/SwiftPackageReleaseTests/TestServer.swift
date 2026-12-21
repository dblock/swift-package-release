import Foundation

@testable import SwiftPackageRelease

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// A request the loopback server received.
struct ServedRequest: Equatable, Sendable {
  let path: String
  let headers: [String: String]
  var method = "GET"
  var body = Data()
}

/// An HTTP server on 127.0.0.1 with a random port, which answers each request with a handler, one connection at a time.
final class TestServer: @unchecked Sendable {
  struct Response: Sendable {
    var status = 200
    var headers: [String: String] = [:]
    var body = Data()
    /// Leaves out `Content-Length`, so the body ends when the connection closes.
    var withoutLength = false

    static func json(_ object: Any) -> Response {
      Response(headers: ["Content-Type": "application/json"], body: try! JSONSerialization.data(withJSONObject: object))
    }
    static func redirect(_ location: String) -> Response { Response(status: 302, headers: ["Location": location]) }
    static func bytes(_ data: Data) -> Response { Response(body: data) }
  }

  private let lock = NSLock()
  private var received: [ServedRequest] = []
  private let socket: Int32
  let port: Int
  private let handler: @Sendable (ServedRequest) -> Response
  private var stopped = false
  private let finished = DispatchSemaphore(value: 0)

  var requests: [ServedRequest] {
    lock.lock()
    defer { lock.unlock() }
    return received
  }

  var url: URL { URL(string: "http://127.0.0.1:\(port)")! }

  init(handler: @escaping @Sendable (ServedRequest) -> Response) throws {
    self.handler = handler
    #if canImport(Glibc)
      let socket = Glibc.socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
    #else
      let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    #endif
    guard socket >= 0 else { throw ReleaseError("Cannot open a socket.") }
    var yes: Int32 = 1
    setsockopt(socket, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = 0
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    let length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let bound = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socket, $0, length) }
    }
    guard bound == 0, listen(socket, 16) == 0 else { throw ReleaseError("Cannot listen on 127.0.0.1.") }
    var actual = sockaddr_in()
    var actualLength = length
    _ = withUnsafeMutablePointer(to: &actual) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(socket, $0, &actualLength) }
    }
    self.socket = socket
    port = Int(UInt16(bigEndian: actual.sin_port))
    let thread = Thread { [self] in serve() }
    thread.start()
  }

  /// Stops accepting and waits for the server to finish, so that its socket number cannot be reused while it still accepts.
  func stop() {
    lock.lock()
    let first = !stopped
    stopped = true
    lock.unlock()
    guard first else { return }
    // Linux wakes `accept` on shutdown, and macOS does not, so a connection wakes it there.
    shutdown(socket, Int32(SHUT_RDWR))
    wake()
    finished.wait()
  }

  private func wake() {
    #if canImport(Glibc)
      let client = Glibc.socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
    #else
      let client = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    #endif
    guard client >= 0 else { return }
    defer { close(client) }
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = UInt16(port).bigEndian
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    _ = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(client, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
    }
  }

  private func serve() {
    defer {
      close(socket)
      finished.signal()
    }
    while true {
      let connection = accept(socket, nil, nil)
      guard connection >= 0 else { return }
      #if canImport(Darwin)
        var yes: Int32 = 1
        setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
      #endif
      lock.lock()
      let done = stopped
      lock.unlock()
      if done {
        close(connection)
        return
      }
      handle(connection)
      close(connection)
    }
  }

  private func handle(_ connection: Int32) {
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while !data.contains(Data("\r\n\r\n".utf8)) {
      let count = read(connection, &buffer, buffer.count)
      guard count > 0 else { return }
      data.append(contentsOf: buffer[0..<count])
    }
    let head = String(decoding: data, as: UTF8.self).components(separatedBy: "\r\n\r\n")[0]
    var lines = head.components(separatedBy: "\r\n")
    let requestLine = lines.removeFirst().split(separator: " ")
    guard requestLine.count >= 2 else { return }
    var headers: [String: String] = [:]
    for line in lines {
      guard let colon = line.firstIndex(of: ":") else { continue }
      headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
    }
    let method = String(requestLine[0])
    var body = Data(data[data.range(of: Data("\r\n\r\n".utf8))!.upperBound...])
    let expected = headers["content-length"].flatMap { Int($0) } ?? 0
    // libcurl, on Linux, waits for this before it sends a larger body.
    if headers["expect"]?.lowercased() == "100-continue", body.count < expected {
      let proceed = Array("HTTP/1.1 100 Continue\r\n\r\n".utf8)
      _ = proceed.withUnsafeBytes { write(connection, $0.baseAddress, $0.count) }
    }
    while body.count < expected {
      let count = read(connection, &buffer, buffer.count)
      guard count > 0 else { return }
      body.append(contentsOf: buffer[0..<count])
    }
    let request = ServedRequest(path: String(requestLine[1]), headers: headers, method: method, body: body)
    lock.lock()
    received.append(request)
    lock.unlock()
    let response = handler(request)
    var text = "HTTP/1.1 \(response.status) Status\r\nConnection: close\r\n"
    if !response.withoutLength && response.headers["Content-Length"] == nil { text += "Content-Length: \(response.body.count)\r\n" }
    for (name, value) in response.headers { text += "\(name): \(value)\r\n" }
    var output = Data((text + "\r\n").utf8)
    // A response to HEAD has no body.
    if method != "HEAD" { output.append(response.body) }
    output.withUnsafeBytes { raw in
      var sent = 0
      while sent < raw.count {
        // A client that has gone away must not stop the tests with SIGPIPE.
        #if canImport(Glibc)
          let count = send(connection, raw.baseAddress! + sent, raw.count - sent, Int32(MSG_NOSIGNAL))
        #else
          let count = send(connection, raw.baseAddress! + sent, raw.count - sent, 0)
        #endif
        guard count > 0 else { return }
        sent += count
      }
    }
  }
}

/// Writes ZIP files without compression, including entries that a safe extraction must refuse.
struct ZipWriter {
  struct Entry {
    var path: String
    var data = Data()
    /// The Unix mode, such as `0o100644` for a file, `0o120777` for a symbolic link, or `0o040755` for a directory.
    var mode: UInt32 = 0o100644
    /// The system that made the entry, 3 for Unix.
    var host = 3
  }

  static func archive(_ entries: [Entry]) -> Data {
    var output = Data()
    var central = Data()
    func le16(_ value: Int, _ data: inout Data) { data.append(contentsOf: [UInt8(value & 0xff), UInt8(value >> 8 & 0xff)]) }
    func le32(_ value: UInt32, _ data: inout Data) { for shift in [0, 8, 16, 24] { data.append(UInt8(value >> UInt32(shift) & 0xff)) } }
    for entry in entries {
      let name = Data(entry.path.utf8)
      let crc = crc32(entry.data)
      let offset = UInt32(output.count)
      le32(0x0403_4b50, &output)
      le16(10, &output)
      le16(0x0800, &output)
      le16(0, &output)
      le16(0, &output)
      le16(0, &output)
      le32(crc, &output)
      le32(UInt32(entry.data.count), &output)
      le32(UInt32(entry.data.count), &output)
      le16(name.count, &output)
      le16(0, &output)
      output.append(name)
      output.append(entry.data)

      le32(0x0201_4b50, &central)
      le16(entry.host << 8 | 20, &central)
      le16(10, &central)
      le16(0x0800, &central)
      le16(0, &central)
      le16(0, &central)
      le16(0, &central)
      le32(crc, &central)
      le32(UInt32(entry.data.count), &central)
      le32(UInt32(entry.data.count), &central)
      le16(name.count, &central)
      le16(0, &central)
      le16(0, &central)
      le16(0, &central)
      le16(0, &central)
      le32(entry.mode << 16, &central)
      le32(offset, &central)
      central.append(name)
    }
    let directoryOffset = UInt32(output.count)
    output.append(central)
    le32(0x0605_4b50, &output)
    le16(0, &output)
    le16(0, &output)
    le16(entries.count, &output)
    le16(entries.count, &output)
    le32(UInt32(central.count), &output)
    le32(directoryOffset, &output)
    le16(0, &output)
    return output
  }

  static func crc32(_ data: Data) -> UInt32 {
    var crc: UInt32 = 0xFFFF_FFFF
    for byte in data {
      crc ^= UInt32(byte)
      for _ in 0..<8 { crc = crc & 1 == 1 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1 }
    }
    return ~crc
  }
}
