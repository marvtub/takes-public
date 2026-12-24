import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private final class StandinRequestResult: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Result<Data, Error>?

    func set(_ result: Result<Data, Error>) {
        lock.lock()
        stored = result
        lock.unlock()
    }

    var value: Result<Data, Error>? {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}

enum StandinRequestError: LocalizedError {
    case invalidURL(String)
    case timedOut(String)
    case missingResponse(String)
    case rejected(path: String, status: Int, body: String)
    case unexpectedBody(path: String, expected: String)
    case missingLog(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL(let address):
            return "Invalid stand-in address: \(address)"
        case .timedOut(let path):
            return "Stand-in request \(path) timed out"
        case .missingResponse(let path):
            return "Stand-in request \(path) returned no response"
        case .rejected(let path, let status, let body):
            let detail = body.isEmpty ? "" : ": \(body)"
            return "Stand-in request \(path) failed with status \(status)\(detail)"
        case .unexpectedBody(let path, let expected):
            return "Stand-in request \(path) returned an unexpected body; expected \(expected)"
        case .missingLog(let body):
            return "The expected stand-in log entry never arrived. Last log: \(body)"
        }
    }
}

func standinData(
    server: String,
    path: String,
    session: URLSession = .shared,
    timeout: TimeInterval = 10,
    waitUntilRequestStarts: (() -> Void)? = nil
) throws -> Data {
    guard let url = URL(string: server + path) else { throw StandinRequestError.invalidURL(server + path) }
    let done = DispatchSemaphore(value: 0)
    let result = StandinRequestResult()
    let task = session.dataTask(with: url) { data, response, error in
        let answer: Result<Data, Error>
        if let error {
            answer = .failure(error)
        } else if let response = response as? HTTPURLResponse {
            let data = data ?? Data()
            if (200..<300).contains(response.statusCode) {
                answer = .success(data)
            } else {
                let body = String(decoding: data.prefix(200), as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                answer = .failure(StandinRequestError.rejected(
                    path: path,
                    status: response.statusCode,
                    body: body
                ))
            }
        } else {
            answer = .failure(StandinRequestError.missingResponse(path))
        }
        result.set(answer)
        done.signal()
    }
    task.resume()
    waitUntilRequestStarts?()
    guard done.wait(timeout: .now() + timeout) == .success else {
        task.cancel()
        throw StandinRequestError.timedOut(path)
    }
    guard let answer = result.value else { throw StandinRequestError.missingResponse(path) }
    return try answer.get()
}

func standinJSON<T>(_ data: Data, path: String, as type: T.Type = T.self) throws -> T {
    let object = try JSONSerialization.jsonObject(with: data)
    guard let value = object as? T else {
        throw StandinRequestError.unexpectedBody(path: path, expected: String(describing: type))
    }
    return value
}

func standinEventually(
    timeout: TimeInterval = 10,
    every: TimeInterval = 0.25,
    _ check: () throws -> Bool
) throws -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while try !check() {
        if Date() > end { return false }
        RunLoop.current.run(until: Date().addingTimeInterval(every))
    }
    return true
}
