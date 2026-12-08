import Foundation

struct APIError: LocalizedError {
    let message: String
    var status: Int = 0
    var errorDescription: String? { message }
    /// The agent asked us to slow down (rate limit). Not worth showing; the next refresh retries.
    var isThrottled: Bool { status == 429 && message == "Slow down." }  // not the bad-key lockout
}

/// Talks to the agent through the local end of the SSH tunnel (127.0.0.1 only).
struct APIClient: Sendable {
    let base: URL
    let token: String
    private let session: URLSession

    init(localPort: Int, token: String) {
        self.base = URL(string: "http://127.0.0.1:\(localPort)/v1")!
        self.token = token
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 15
        cfg.httpCookieStorage = nil
        cfg.urlCache = nil
        cfg.connectionProxyDictionary = [:]  // never send the token through a system proxy
        self.session = URLSession(configuration: cfg)
    }

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }()

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.keyEncodingStrategy = .convertToSnakeCase
        return e
    }()

    private func send<T: Decodable>(_ method: String, _ path: String, body: Data? = nil) async throws -> T {
        // Plain string join so query strings like ?reboot=true survive.
        guard let url = URL(string: base.absoluteString + "/" + path) else { throw APIError(message: "Bad request.") }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw APIError(message: "No response from agent.") }
        guard (200..<300).contains(http.statusCode) else {
            throw APIError(message: Self.errorMessage(data, http.statusCode), status: http.statusCode)
        }
        return try Self.decoder.decode(T.self, from: data)
    }

    private func send<T: Decodable, B: Encodable>(_ method: String, _ path: String, json: B) async throws -> T {
        try await send(method, path, body: try Self.encoder.encode(json))
    }

    /// FastAPI errors are either {"detail": "text"} or {"detail": [{"msg": ...}, ...]}.
    private static func errorMessage(_ data: Data, _ code: Int) -> String {
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let s = obj["detail"] as? String { return s }
            if let list = obj["detail"] as? [[String: Any]] {
                return list.compactMap { item -> String? in
                    guard let msg = item["msg"] as? String else { return nil }
                    let field = (item["loc"] as? [Any])?.last.map { "\($0): " } ?? ""
                    return field + msg
                }.joined(separator: "\n")
            }
        }
        switch code {
        case 401: return "The agent rejected the token. Check Settings."
        case 429: return "Too many requests. Wait a minute and try again."
        default: return "Agent error (HTTP \(code))."
        }
    }

    // MARK: endpoints

    struct Health: Codable { let ok: Bool; let version: String }

    func health() async throws -> Health { try await send("GET", "health") }
    func limits() async throws -> Limits { try await send("GET", "limits") }
    func host() async throws -> HostInfo { try await send("GET", "host") }
    func storage() async throws -> StorageInfo { try await send("GET", "storage") }
    func cleanStorage() async throws -> Job { try await send("POST", "storage/clean") }
    func vms() async throws -> [VM] { (try await send("GET", "vms") as VMList).vms }
    func jobs() async throws -> [Job] { (try await send("GET", "jobs") as JobList).jobs }
    func job(_ id: String) async throws -> Job { try await send("GET", "jobs/\(id)") }

    func createVM(_ r: CreateVMRequest) async throws -> Job { try await send("POST", "vms", json: r) }
    func start(_ name: String) async throws -> Job { try await send("POST", "vms/\(name)/start") }
    func stop(_ name: String) async throws -> Job { try await send("POST", "vms/\(name)/stop") }
    func delete(_ name: String) async throws -> Job { try await send("DELETE", "vms/\(name)") }

    func update(_ name: String, reboot: Bool) async throws -> Job {
        try await send("POST", "vms/\(name)/update" + (reboot ? "?reboot=true" : ""))
    }

    struct JobsWrapper: Codable { let jobs: [Job] }
    func updateAll(reboot: Bool) async throws -> [Job] {
        (try await send("POST", "update-all" + (reboot ? "?reboot=true" : "")) as JobsWrapper).jobs
    }

    func console(_ name: String) async throws -> ConsoleInfo { try await send("GET", "vms/\(name)/console") }

    struct HostnameRequest: Codable { let hostname: String }
    func setHostname(_ name: String, _ host: String) async throws -> Job {
        try await send("POST", "vms/\(name)/hostname", json: HostnameRequest(hostname: host))
    }

    func desktop(_ name: String) async throws -> DesktopInfo { try await send("GET", "vms/\(name)/desktop") }

    func setKeepAwake(_ name: String, _ keep: Bool) async throws {
        struct OK: Codable { let ok: Bool }
        let _: OK = try await send("PUT", "vms/\(name)/keep-awake", json: KeepAwakeRequest(keepAwake: keep))
    }

    // MARK: snapshots, clone, ports, export/import

    struct LabelBody: Codable { let label: String }
    struct NameBody: Codable { let name: String }

    func snapshots(_ vm: String) async throws -> [Snapshot] {
        (try await send("GET", "vms/\(vm)/snapshots") as SnapshotList).snapshots
    }
    func snapshot(_ vm: String, label: String) async throws -> Job {
        try await send("POST", "vms/\(vm)/snapshots", json: LabelBody(label: label))
    }
    func restore(_ vm: String, snapshot id: String) async throws -> Job {
        try await send("POST", "vms/\(vm)/snapshots/\(id)/restore")
    }
    func deleteSnapshot(_ vm: String, id: String) async throws {
        struct OK: Codable { let ok: Bool }
        let _: OK = try await send("DELETE", "vms/\(vm)/snapshots/\(id)")
    }
    func clone(_ vm: String, to newName: String) async throws -> Job {
        try await send("POST", "vms/\(vm)/clone", json: NameBody(name: newName))
    }
    func ports(_ vm: String) async throws -> [PortInfo] { (try await send("GET", "vms/\(vm)/ports") as PortList).ports }
    func export(_ vm: String) async throws -> Job { try await send("POST", "vms/\(vm)/export") }

    /// Large files: no 15-second limit, streamed to and from disk.
    private var bulk: URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 600
        cfg.timeoutIntervalForResource = 6 * 3600
        cfg.httpCookieStorage = nil
        cfg.urlCache = nil
        cfg.connectionProxyDictionary = [:]
        return URLSession(configuration: cfg)
    }

    func download(export file: String, to dest: URL) async throws {
        guard let url = URL(string: base.absoluteString + "/exports/" + file) else { throw APIError(message: "Bad file name.") }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (tmp, resp) = try await bulk.download(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw APIError(message: "Download failed.")
        }
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: tmp, to: dest)
    }

    func importVM(file: URL, name: String) async throws -> Job {
        guard let url = URL(string: base.absoluteString + "/imports?name=" + name) else { throw APIError(message: "Bad name.") }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let (data, resp) = try await bulk.upload(for: req, fromFile: file)
        guard let http = resp as? HTTPURLResponse else { throw APIError(message: "No response from agent.") }
        guard (200..<300).contains(http.statusCode) else { throw APIError(message: Self.errorMessage(data, http.statusCode)) }
        return try Self.decoder.decode(Job.self, from: data)
    }

    /// Upload a standard disk image (.qcow2 .img .raw .vmdk .vdi .vhdx .vhd .ova) to make a server VM.
    func importImage(file: URL, name: String, cpus: Int, memoryGib: Double, diskGib: Int) async throws -> Job {
        guard var comps = URLComponents(string: base.absoluteString + "/images") else { throw APIError(message: "Bad request.") }
        comps.queryItems = [
            URLQueryItem(name: "name", value: name),
            URLQueryItem(name: "filename", value: file.lastPathComponent),
            URLQueryItem(name: "cpus", value: String(cpus)),
            URLQueryItem(name: "memory_gib", value: String(memoryGib)),
            URLQueryItem(name: "disk_gib", value: String(diskGib)),
        ]
        guard let url = comps.url else { throw APIError(message: "Bad request.") }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let (data, resp) = try await bulk.upload(for: req, fromFile: file)
        guard let http = resp as? HTTPURLResponse else { throw APIError(message: "No response from agent.") }
        guard (200..<300).contains(http.statusCode) else { throw APIError(message: Self.errorMessage(data, http.statusCode)) }
        return try Self.decoder.decode(Job.self, from: data)
    }

    func schedules() async throws -> [Schedule] { (try await send("GET", "schedules") as ScheduleList).schedules }
    func addSchedule(_ r: ScheduleRequest) async throws -> Schedule { try await send("POST", "schedules", json: r) }
    func deleteSchedule(_ id: String) async throws {
        struct OK: Codable { let ok: Bool }
        let _: OK = try await send("DELETE", "schedules/\(id)")
    }
}
