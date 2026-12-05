import Foundation
import Synchronization
import Testing

@testable import Cadence

/// Serves canned HTTP answers inside the URL loading system; no sockets are opened.
nonisolated final class StubProtocol: URLProtocol {
  struct Reply: Sendable {
    let status: Int
    let body: String
  }

  static let reply = Mutex<Reply>(Reply(status: 200, body: "{}"))
  static let lastRequest = Mutex<(url: URL?, method: String?, contentType: String?, body: Data)?>(nil)

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    var body = request.httpBody ?? Data()
    if body.isEmpty, let stream = request.httpBodyStream {
      stream.open()
      var buffer = [UInt8](repeating: 0, count: 4096)
      while stream.hasBytesAvailable {
        let count = stream.read(&buffer, maxLength: buffer.count)
        if count <= 0 { break }
        body.append(buffer, count: count)
      }
      stream.close()
    }
    let captured = (request.url, request.httpMethod, request.value(forHTTPHeaderField: "Content-Type"), body)
    Self.lastRequest.withLock { $0 = captured }
    let reply = Self.reply.withLock { $0 }
    let response = HTTPURLResponse(
      url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1",
      headerFields: ["Content-Type": "application/json"])!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data(reply.body.utf8))
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}

@Suite("HTTP analysis service", .serialized)
struct HTTPServiceTests {
  let service: HTTPAnalysisService
  let audio: URL

  init() throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubProtocol.self]
    service = HTTPAnalysisService(
      baseURL: URL(string: "http://127.0.0.1:8765")!, session: URLSession(configuration: configuration))
    audio = URL.temporaryDirectory.appending(path: "stub-\(UUID().uuidString).wav")
    try Data("RIFF....WAVE".utf8).write(to: audio)
  }

  @Test func redirectDelegateRejectsBodyPreservingRedirect() async throws {
    let local = AnalysisEndpoint.defaultBaseURL
    let destination = URLRequest(url: URL(string: "https://example.org")!)
    let response = try #require(HTTPURLResponse(url: local, statusCode: 307, httpVersion: nil,
      headerFields: ["Location": destination.url!.absoluteString]))
    let redirect: URLRequest? = await withCheckedContinuation { continuation in
      RejectRedirects().urlSession(service.session,
        task: service.session.dataTask(with: local), willPerformHTTPRedirection: response,
        newRequest: destination) { continuation.resume(returning: $0) }
    }
    #expect(redirect == nil)
  }

  @Test func postsMultipartAndDecodes() async throws {
    StubProtocol.reply.withLock {
      $0 = .init(status: 200, body: ContractTests.response(verdict: "substitution"))
    }
    let word = try #require(WordLibrary.word("rabbit", soundID: "r"))
    let response = try await service.analyze(AnalysisRequest(word: word, age: 9), audio: audio)
    #expect(response.targets.first?.verdict == .substitution)
    let request = try #require(StubProtocol.lastRequest.withLock { $0 })
    #expect(request.url?.path() == "/v1/analyze")
    #expect(request.method == "POST")
    #expect(request.contentType?.hasPrefix("multipart/form-data; boundary=") == true)
    let body = String(decoding: request.body, as: UTF8.self)
    #expect(body.contains("\"age\":9"))
    #expect(body.contains("RIFF....WAVE"))
  }

  @Test func healthEndpoint() async throws {
    StubProtocol.reply.withLock { $0 = .init(status: 200, body: #"{"ok":true,"model_version":"v9"}"#) }
    let health = try await service.health()
    #expect(health.modelVersion == "v9")
    #expect(StubProtocol.lastRequest.withLock { $0?.url?.path() } == "/v1/health")
  }

  @Test func serviceErrorsCarryTheCode() async throws {
    StubProtocol.reply.withLock {
      $0 = .init(status: 422, body: #"{"error":"bad_audio","message":"not a WAV"}"#)
    }
    let word = try #require(WordLibrary.word("sun", soundID: "s"))
    await #expect(throws: AnalysisError.service(status: 422, code: "bad_audio")) {
      try await service.analyze(AnalysisRequest(word: word, age: nil), audio: audio)
    }
  }

  @Test func malformedBodyIsABadResponse() async throws {
    StubProtocol.reply.withLock { $0 = .init(status: 200, body: #"{"surprise":1}"#) }
    let word = try #require(WordLibrary.word("sun", soundID: "s"))
    await #expect(throws: AnalysisError.badResponse) {
      try await service.analyze(AnalysisRequest(word: word, age: nil), audio: audio)
    }
  }
}
