import Foundation

/// Listens to one recorded attempt and reports what it heard. Implementations: the loopback
/// HTTP service today; an on-device Core ML implementation can conform later without any
/// change to the practice flow.
nonisolated protocol AnalysisService: Sendable {
  func health() async throws -> ServiceHealth
  func analyze(_ request: AnalysisRequest, audio: URL) async throws -> AnalysisResponse
}

nonisolated enum AnalysisError: Error, Equatable, Sendable {
  /// The service could not be reached (not running, wrong address, timed out).
  case unreachable
  /// The service answered with an error body or an unexpected status.
  case service(status: Int, code: String?)
  /// The service answered with something that isn't the v1 contract.
  case badResponse
}

/// Where the feedback service lives. Stored in UserDefaults so Settings › Feedback service can
/// point the app at a Mac on the home network.
nonisolated enum AnalysisEndpoint {
  static let defaultBaseURL = URL(string: "http://127.0.0.1:8765")!
  private static let key = "analysis.baseURL"

  static func baseURL(in defaults: UserDefaults = .standard) -> URL {
    defaults.string(forKey: key).flatMap(parse) ?? defaultBaseURL
  }

  static func setBaseURL(_ url: URL?, in defaults: UserDefaults = .standard) {
    if let url { defaults.set(url.absoluteString, forKey: key) } else { defaults.removeObject(forKey: key) }
  }

  /// Accepts "192.168.1.20:8765" or a full URL on this device or the local network.
  /// Returns nil for anything else, so a child's recordings can't be pointed at the internet.
  static func parse(_ text: String) -> URL? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    let candidate = trimmed.contains("://") ? trimmed : "http://\(trimmed)"
    guard let parts = URLComponents(string: candidate),
      ["http", "https"].contains(parts.scheme?.lowercased() ?? ""),
      parts.user == nil, parts.password == nil, let host = parts.percentEncodedHost,
      isLocal(host), let url = parts.url else { return nil }
    return url
  }

  static func isLocal(_ host: String) -> Bool {
    if ["localhost", "::1", "[::1]"].contains(host.lowercased()) { return true }
    let labels = host.split(separator: ".", omittingEmptySubsequences: false)
    guard labels.count == 4 else { return false }
    var parts: [Int] = []
    for label in labels {
      guard let value = UInt8(label), String(value) == label else { return false }
      parts.append(Int(value))
    }
    switch (parts[0], parts[1]) {
    case (127, _), (10, _), (192, 168): return true
    case (172, let b): return (16...31).contains(b)
    default: return false
    }
  }
}

nonisolated struct HTTPAnalysisService: AnalysisService {
  let baseURL: URL
  var session: URLSession = .shared
  /// Long enough for a busy Mac; short enough that a child isn't left waiting.
  var timeout: TimeInterval = 8

  func health() async throws -> ServiceHealth {
    var request = URLRequest(url: baseURL.appending(path: "v1/health"))
    request.timeoutInterval = 3
    let (data, response) = try await send(request)
    try Self.check(response, data: data)
    do { return try JSONDecoder().decode(ServiceHealth.self, from: data) } catch {
      throw AnalysisError.badResponse
    }
  }

  func analyze(_ analysis: AnalysisRequest, audio: URL) async throws -> AnalysisResponse {
    let boundary = "cadence-\(UUID().uuidString)"
    var request = URLRequest(url: baseURL.appending(path: "v1/analyze"))
    request.httpMethod = "POST"
    request.timeoutInterval = timeout
    request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
    let audioData = try Data(contentsOf: audio)
    request.httpBody = try Self.multipartBody(
      request: analysis, audio: audioData, boundary: boundary)
    let (data, response) = try await send(request)
    try Self.check(response, data: data)
    do { return try JSONDecoder().decode(AnalysisResponse.self, from: data) } catch {
      throw AnalysisError.badResponse
    }
  }

  static func multipartBody(request: AnalysisRequest, audio: Data, boundary: String) throws
    -> Data
  {
    var body = Data()
    func line(_ string: String) { body.append(Data((string + "\r\n").utf8)) }
    line("--\(boundary)")
    line("Content-Disposition: form-data; name=\"request\"")
    line("Content-Type: application/json")
    line("")
    body.append(try JSONEncoder().encode(request))
    line("")
    line("--\(boundary)")
    line("Content-Disposition: form-data; name=\"audio\"; filename=\"attempt.wav\"")
    line("Content-Type: audio/wav")
    line("")
    body.append(audio)
    line("")
    line("--\(boundary)--")
    return body
  }

  private func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
    do { return try await session.data(for: request, delegate: RejectRedirects()) } catch {
      throw AnalysisError.unreachable
    }
  }

  private static func check(_ response: URLResponse, data: Data) throws {
    guard let http = response as? HTTPURLResponse else { throw AnalysisError.badResponse }
    guard (200..<300).contains(http.statusCode) else {
      let body = try? JSONDecoder().decode(ServiceErrorBody.self, from: data)
      throw AnalysisError.service(status: http.statusCode, code: body?.error)
    }
  }
}


nonisolated final class RejectRedirects: NSObject, URLSessionTaskDelegate {
  func urlSession(_ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
}
