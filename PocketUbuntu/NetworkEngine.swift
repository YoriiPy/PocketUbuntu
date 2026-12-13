import Foundation
import Network

struct HTTPResult {
    var status: Int
    var headers: [String: String]
    var data: Data
    var error: String?
}

enum NetworkEngine {
    static func fetch(urlString: String, method: String = "GET", headers: [String: String] = [:], body: Data? = nil, timeout: TimeInterval = 30) -> HTTPResult {
        var raw = urlString
        if !raw.contains("://") { raw = "https://" + raw }
        guard let url = URL(string: raw) else {
            return HTTPResult(status: 0, headers: [:], data: Data(), error: "неверный URL: \(urlString)")
        }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("PocketUbuntu/3.0 (iOS; Linux-like terminal)", forHTTPHeaderField: "User-Agent")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout + 30
        let session = URLSession(configuration: config)
        let semaphore = DispatchSemaphore(value: 0)
        var result = HTTPResult(status: 0, headers: [:], data: Data(), error: "нет ответа")
        let task = session.dataTask(with: request) { data, response, error in
            if let error = error {
                result = HTTPResult(status: 0, headers: [:], data: Data(), error: error.localizedDescription)
            } else {
                let http = response as? HTTPURLResponse
                var heads: [String: String] = [:]
                if let http = http {
                    for (key, value) in http.allHeaderFields {
                        heads[String(describing: key)] = String(describing: value)
                    }
                }
                result = HTTPResult(status: http?.statusCode ?? 0, headers: heads, data: data ?? Data(), error: nil)
            }
            semaphore.signal()
        }
        task.resume()
        if semaphore.wait(timeout: .now() + timeout + 35) == .timedOut {
            task.cancel()
            return HTTPResult(status: 0, headers: [:], data: Data(), error: "тайм-аут \(Int(timeout))с")
        }
        session.finishTasksAndInvalidate()
        return result
    }

    static func resolve(_ host: String) -> [String] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var info: UnsafeMutablePointer<addrinfo>?
        let code = getaddrinfo(host, nil, &hints, &info)
        guard code == 0, let first = info else { return [] }
        defer { freeaddrinfo(info) }
        var out: [String] = []
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let node = cursor {
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(node.pointee.ai_addr, node.pointee.ai_addrlen, &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                let ip = String(cString: buffer)
                if !out.contains(ip) { out.append(ip) }
            }
            cursor = node.pointee.ai_next
        }
        return out
    }

    static func tcpProbe(host: String, port: UInt16, timeout: TimeInterval = 5) -> (ok: Bool, ms: Int, error: String?) {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return (false, 0, "неверный порт") }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        let semaphore = DispatchSemaphore(value: 0)
        var outcome: (Bool, String?) = (false, "тайм-аут")
        let start = Date()
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                outcome = (true, nil)
                semaphore.signal()
            case .failed(let error):
                outcome = (false, error.localizedDescription)
                semaphore.signal()
            case .waiting(let error):
                outcome = (false, error.localizedDescription)
                semaphore.signal()
            default:
                break
            }
        }
        connection.start(queue: DispatchQueue.global(qos: .userInitiated))
        _ = semaphore.wait(timeout: .now() + timeout)
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        connection.cancel()
        return (outcome.0, ms, outcome.1)
    }

    static func tcpExchange(host: String, port: UInt16, send: Data, timeout: TimeInterval = 8) -> (data: Data, error: String?) {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return (Data(), "неверный порт") }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        let semaphore = DispatchSemaphore(value: 0)
        var received = Data()
        var failure: String?
        var finished = false
        func finish() {
            if !finished {
                finished = true
                semaphore.signal()
            }
        }
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                if !send.isEmpty {
                    connection.send(content: send, completion: .contentProcessed { _ in })
                }
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
                    if let data = data { received.append(data) }
                    if let error = error { failure = error.localizedDescription }
                    if isComplete || error != nil { finish() }
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + 2.5) { finish() }
            case .failed(let error):
                failure = error.localizedDescription
                finish()
            case .waiting(let error):
                failure = error.localizedDescription
                finish()
            default:
                break
            }
        }
        connection.start(queue: DispatchQueue.global(qos: .userInitiated))
        _ = semaphore.wait(timeout: .now() + timeout)
        connection.cancel()
        return (received, failure)
    }

    static func dnsOverHTTPS(name: String, type: String) -> [String] {
        let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? name
        let url = "https://cloudflare-dns.com/dns-query?name=\(encoded)&type=\(type)"
        let result = fetch(urlString: url, headers: ["Accept": "application/dns-json"], timeout: 15)
        guard result.error == nil,
              let object = try? JSONSerialization.jsonObject(with: result.data) as? [String: Any],
              let answers = object["Answer"] as? [[String: Any]] else {
            return []
        }
        return answers.compactMap { answer in
            guard let data = answer["data"] as? String else { return nil }
            let ttl = answer["TTL"] as? Int ?? 0
            return "\(name). \(ttl) IN \(type) \(data)"
        }
    }
}
