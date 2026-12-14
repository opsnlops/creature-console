import Foundation
import Logging
import Tracing

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

public final class CreatureServerClient: CreatureServerClientProtocol, Sendable {

    public static let shared = CreatureServerClient()
    typealias HTTPDataLoader = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    /// Streams a response body to a file instead of memory. The returned file belongs to the
    /// caller, which must move or delete it.
    typealias HTTPFileLoader = @Sendable (URLRequest) async throws -> (URL, URLResponse)

    struct HTTPResponseData: Sendable {
        let data: Data
        let statusCode: Int
        let contentDisposition: String?
        let responseURL: URL?
        let responseDiagnostics: String
    }

    /// A successful response whose body was streamed to a temporary file the caller now owns.
    struct HTTPFileResponse: Sendable {
        let fileURL: URL
        let contentDisposition: String?
    }

    // WebSocket processing stuff
    private let _processor: CreatureLock<MessageProcessor?>

    var processor: MessageProcessor? {
        get { _processor.withLock { $0 } }
        set { _processor.withLock { $0 = newValue } }
    }

    private let _webSocketClient: CreatureLock<WebSocketClient?>

    var webSocketClient: WebSocketClient? {
        get { _webSocketClient.withLock { $0 } }
        set { _webSocketClient.withLock { $0 = newValue } }
    }

    private let _logger: CreatureLock<Logging.Logger>
    private let _userAgent: CreatureLock<String?>
    private let httpDataLoader: HTTPDataLoader
    private let httpFileLoader: HTTPFileLoader
    private let _serverHostname: CreatureLock<String>
    private let _serverPort: CreatureLock<Int>
    private let _useTLS: CreatureLock<Bool>
    private let _serverProxyHost: CreatureLock<String?>
    private let _apiKey: CreatureLock<String?>

    var logger: Logging.Logger { _logger.withLock { $0 } }

    /// How much the client logs, `.info` unless the caller says otherwise. A daemon passes the
    /// level it was started with: everything logged here is exported over OTLP, and a level
    /// pinned at `.debug` once made up three quarters of creature-mqtt's Honeycomb events
    /// (#334). Each request's own lines (its URL, routing and response) log at `.trace`; the
    /// request's span already carries its method, URL, status and client request id.
    public var logLevel: Logging.Logger.Level {
        get { _logger.withLock { $0.logLevel } }
        set { _logger.withLock { $0.logLevel = newValue } }
    }

    /// Sent as `User-Agent` on every REST request and the websocket upgrade, so the server can
    /// tell which program called. Build it with ``userAgent(service:version:)``. Left nil, the
    /// platform's own is sent (on Linux, FoundationNetworking's curl string).
    public var userAgent: String? {
        get { _userAgent.withLock { $0 } }
        set { _userAgent.withLock { $0 = newValue } }
    }

    /// `creature-mqtt/2.113.3`: the `User-Agent` a program sends, from its OpenTelemetry
    /// `service.name` and its version.
    public static func userAgent(service: String, version: String) -> String {
        "\(service)/\(version)"
    }

    public var serverHostname: String {
        get { _serverHostname.withLock { $0 } }
        set { _serverHostname.withLock { $0 = newValue } }
    }

    public var serverPort: Int {
        get { _serverPort.withLock { $0 } }
        set { _serverPort.withLock { $0 = newValue } }
    }

    public var useTLS: Bool {
        get { _useTLS.withLock { $0 } }
        set { _useTLS.withLock { $0 = newValue } }
    }

    public var serverProxyHost: String? {
        get { _serverProxyHost.withLock { $0 } }
        set { _serverProxyHost.withLock { $0 = newValue } }
    }

    public var apiKey: String? {
        get { _apiKey.withLock { $0 } }
        set { _apiKey.withLock { $0 = newValue } }
    }


    public enum UrlType {
        case http
        case websocket
    }


    public convenience init() {
        self.init { request in
            #if canImport(FoundationNetworking)
                try await URLSession.shared.data(for: request)
            #else
                try await CreatureServerClient.cachingSession.data(for: request)
            #endif
        }
    }

    #if !canImport(FoundationNetworking)
        /// The session backing the real client (`.shared`). Its configuration owns a cache large
        /// enough to actually store immutable sound renditions — `URLCache` refuses to keep a
        /// single response larger than ~5% of capacity, and the default cache is far too small for
        /// multi-MB MP3/Ogg. Owning our own session (rather than mutating the process-global
        /// `URLCache.shared`) avoids the ordering trap where a session created before the swap
        /// would have captured the old, tiny cache. Per-request `cachePolicy` still governs each
        /// call, so mutable list reads bypass the cache via `.reloadIgnoringLocalCacheData`.
        ///
        /// Apple platforms only: swift-corelibs-Foundation (Linux CLI tools) lacks the
        /// `URLCache(memoryCapacity:diskCapacity:)` initializer, and the one-shot CLI has no use
        /// for a sized cache anyway.
        private static let cachingSession: URLSession = {
            let configuration = URLSessionConfiguration.default
            configuration.urlCache = URLCache(
                memoryCapacity: 32 * 1024 * 1024, diskCapacity: 256 * 1024 * 1024)
            return URLSession(configuration: configuration)
        }()
    #endif

    /// Downloads straight to disk, so a multi-hundred-MB 17-channel WAV never sits in memory.
    /// Deliberately not the caching session: these are one-off downloads far too big to cache.
    /// The file is moved out of URLSession's temporary location at once, so it outlives the call.
    @Sendable
    static func downloadToTemporaryFile(_ request: URLRequest) async throws -> (URL, URLResponse) {
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("creature-download-\(UUID().uuidString)")
        #if canImport(FoundationNetworking)
            // swift-corelibs-Foundation has no async download task; the Linux CLI doesn't
            // download big files through this path, so buffering is fine there.
            let (data, response) = try await URLSession.shared.data(for: request)
            try data.write(to: destination)
            return (destination, response)
        #else
            let (location, response) = try await URLSession.shared.download(for: request)
            try FileManager.default.moveItem(at: location, to: destination)
            return (destination, response)
        #endif
    }

    init(
        httpDataLoader: @escaping HTTPDataLoader,
        httpFileLoader: @escaping HTTPFileLoader = CreatureServerClient.downloadToTemporaryFile
    ) {
        var logger = Logging.Logger(label: "io.opsnlops.creature-controller.common")
        logger.logLevel = .info
        self._logger = CreatureLock(initialState: logger)
        self._userAgent = CreatureLock(initialState: nil)
        self.httpDataLoader = httpDataLoader
        self.httpFileLoader = httpFileLoader
        self._processor = CreatureLock(initialState: nil)
        self._webSocketClient = CreatureLock(initialState: nil)
        self._serverHostname = CreatureLock(
            initialState: UserDefaults.standard.string(forKey: "serverAddress") ?? "127.0.0.1")
        self._serverPort = CreatureLock(
            initialState: UserDefaults.standard.integer(forKey: "serverPort"))
        self._useTLS = CreatureLock(
            initialState: UserDefaults.standard.object(forKey: "serverUseTLS") as? Bool ?? true)
        self._serverProxyHost = CreatureLock(
            initialState: UserDefaults.standard.string(forKey: "serverProxyHost"))
        self._apiKey = CreatureLock(initialState: nil)
        self.logger.info("Created new CreatureServerRestful")
    }

    /**
     Returns the URL to our server

     @param type Which type of URL to make (http or websocket)
     */
    public func makeBaseURL(_ type: UrlType) -> String {
        let transport: CreatureServiceConnection.Transport =
            switch type {
            case .http: .http
            case .websocket: .websocket
            }
        return connectionConfiguration.baseURLString(
            transport: transport,
            pathPrefix: "/api/v1"
        )
    }

    public func connect(
        serverHostname: String, serverPort: Int, useTLS: Bool, serverProxyHost: String? = nil,
        apiKey: String? = nil
    ) throws {
        self.serverHostname = serverHostname
        self.serverPort = serverPort
        self.useTLS = useTLS
        self.serverProxyHost = serverProxyHost
        self.apiKey = apiKey

        if let proxy = serverProxyHost, apiKey != nil {
            logger.info(
                "Set the server hostname to \(serverHostname) and the port to \(serverPort) via proxy \(proxy)"
            )
        } else {
            logger.info(
                "Set the server hostname to \(serverHostname) and the port to \(serverPort)")
        }
    }

    public func close() {

        // Nothing at the moment - most likely we should close the websocket here
    }

    public func getHostname() -> String {
        return self.serverHostname
    }


    /**
     Helper function to URL encode a string
     */
    public func urlEncode(_ string: String) -> String? {
        return string.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)
    }

    /**
     Creates a configured URLRequest with proper headers for proxy support

     This method ensures all HTTP requests to the server include the necessary headers
     for proxy authentication and routing, regardless of where in the app they originate.

     - Parameter url: The URL to create the request for
     - Returns: A URLRequest configured with API key and Host headers as needed, the
       `User-Agent`, and the trace context
     */
    public func createConfiguredURLRequest(for url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        connectionConfiguration.applyProxyHeaders(to: &request)
        if let userAgent {
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        }

        // Inject W3C Trace Context headers (traceparent, tracestate) for distributed
        // tracing. When OTel is not bootstrapped, the no-op instrument skips injection.
        if let context = ServiceContext.current {
            var headers: [String: String] = [:]
            InstrumentationSystem.instrument.inject(
                context, into: &headers, using: HTTPHeadersInjector())
            for (key, value) in headers {
                request.setValue(value, forHTTPHeaderField: key)
            }
        }

        return request
    }

    private var connectionConfiguration: CreatureServiceConnection {
        CreatureServiceConnection(
            hostname: serverHostname,
            port: serverPort,
            usesTLS: useTLS,
            proxyHostname: serverProxyHost,
            proxyAPIKey: apiKey
        )
    }


    func fetchData<T: Decodable>(_ url: URL, returnType: T.Type) async -> Result<T, ServerError> {
        let response = await fetchDataResponse(url)
        switch response {
        case .success(let response):
            return decodeResponse(response.data, returnType: returnType)
        case .failure(let error):
            return .failure(error)
        }
    }


    // Generic method to send data via a POST request and decode the response
    func sendData<T: Decodable, U: Encodable>(
        _ url: URL, method: String = "POST", body: U, returnType: T.Type
    ) async -> Result<T, ServerError> {
        let response = await sendDataResponse(url, method: method, body: body)
        switch response {
        case .success(let response):
            return decodeResponse(response.data, returnType: returnType)
        case .failure(let error):
            return .failure(error)
        }
    }


    func sendRawJson<T: Decodable>(
        _ url: URL, method: String = "POST", rawJson: String, returnType: T.Type
    ) async -> Result<T, ServerError> {
        let response = await sendRawJsonResponse(url, method: method, rawJson: rawJson)
        switch response {
        case .success(let response):
            return decodeResponse(response.data, returnType: returnType)
        case .failure(let error):
            return .failure(error)
        }
    }

    // MARK: - Path-based overloads
    //
    // Every REST method used to hand-roll the same three lines: build the URL from the HTTP
    // base + a path, `guard` it (returning the same "unable to make base URL" failure), and
    // log it. These overloads own that so callers just pass a `path:`.

    /// Builds the REST URL for `path` against the HTTP base, or `nil` if the result isn't a
    /// valid URL.
    func makeURL(_ path: String) -> URL? {
        URL(string: makeBaseURL(.http) + path)
    }

    func fetchData<T: Decodable>(path: String, returnType: T.Type) async -> Result<T, ServerError> {
        guard let url = makeURL(path) else {
            return .failure(.serverError("unable to make base URL"))
        }
        logger.trace("Using URL: \(url)")
        return await fetchData(url, returnType: returnType)
    }

    func fetchDataResponse(
        path: String, cachePolicy: URLRequest.CachePolicy = .reloadIgnoringLocalCacheData
    ) async -> Result<HTTPResponseData, ServerError> {
        guard let url = makeURL(path) else {
            return .failure(.serverError("unable to make base URL"))
        }
        logger.trace("Using URL: \(url)")
        return await fetchDataResponse(url, cachePolicy: cachePolicy)
    }

    func sendData<T: Decodable, U: Encodable>(
        path: String, method: String = "POST", body: U, returnType: T.Type
    ) async -> Result<T, ServerError> {
        guard let url = makeURL(path) else {
            return .failure(.serverError("unable to make base URL"))
        }
        logger.trace("Using URL: \(url)")
        return await sendData(url, method: method, body: body, returnType: returnType)
    }

    func sendDataResponse<U: Encodable>(
        path: String, method: String = "POST", body: U,
        successStatusCodes: Set<Int> = [200, 201, 202]
    ) async -> Result<HTTPResponseData, ServerError> {
        guard let url = makeURL(path) else {
            return .failure(.serverError("unable to make base URL"))
        }
        logger.trace("Using URL: \(url)")
        return await sendDataResponse(
            url, method: method, body: body, successStatusCodes: successStatusCodes)
    }

    /// Send a request with no body at all — for action and delete endpoints that take no
    /// payload. Encoding a placeholder (`{}`) here is not harmless: server endpoints that
    /// declare no body never drain those two bytes, and on a keep-alive connection they get
    /// parsed as the start of the *next* request's method (`{}GET …`), failing its routing
    /// (#75, creature-server#142).
    func sendData<T: Decodable>(
        path: String, method: String, returnType: T.Type
    ) async -> Result<T, ServerError> {
        guard let url = makeURL(path) else {
            return .failure(.serverError("unable to make base URL"))
        }
        logger.trace("Using URL: \(url)")
        let response = await sendDataResponse(url, method: method)
        switch response {
        case .success(let response):
            return decodeResponse(response.data, returnType: returnType)
        case .failure(let error):
            return .failure(error)
        }
    }

    /// Bodyless request primitive: no `httpBody`, no Content-Type.
    func sendDataResponse(
        _ url: URL,
        method: String,
        successStatusCodes: Set<Int> = [200, 201, 202]
    ) async -> Result<HTTPResponseData, ServerError> {
        var request = createConfiguredURLRequest(for: url)
        request.httpMethod = method

        return await performRequest(
            request,
            method: method,
            url: url,
            successStatusCodes: successStatusCodes
        )
    }

    func sendRawJson<T: Decodable>(
        path: String, method: String = "POST", rawJson: String, returnType: T.Type
    ) async -> Result<T, ServerError> {
        guard let url = makeURL(path) else {
            return .failure(.serverError("unable to make base URL"))
        }
        logger.trace("Using URL: \(url)")
        return await sendRawJson(url, method: method, rawJson: rawJson, returnType: returnType)
    }

    func fetchDataResponse(
        _ url: URL, cachePolicy: URLRequest.CachePolicy = .reloadIgnoringLocalCacheData
    ) async -> Result<HTTPResponseData, ServerError> {
        var request = createConfiguredURLRequest(for: url)
        // Default: never serve a REST read from the URL cache. Mutable list endpoints send no
        // cache-control, so CFNetwork would heuristically cache 200s and could hand a stale list
        // back to a cache rebuild right after a save (e.g. a newly-added tile missing in perform
        // mode). Our SwiftData layer *is* the cache, refreshed via websocket invalidation.
        //
        // Callers pass `.useProtocolCachePolicy` for provably-immutable resources (sound
        // renditions, which the server marks `Cache-Control: immutable`) so replays are served
        // from cache instead of re-fetched/re-encoded.
        request.cachePolicy = cachePolicy

        return await performRequest(
            request,
            method: "GET",
            url: url,
            successStatusCodes: [200]
        )
    }

    func sendDataResponse<U: Encodable>(
        _ url: URL,
        method: String = "POST",
        body: U,
        successStatusCodes: Set<Int> = [200, 201, 202]
    ) async -> Result<HTTPResponseData, ServerError> {
        let requestBody: Data
        do {
            requestBody = try JSONEncoder().encode(body)
        } catch {
            logger.error("Encoding error: \(error.localizedDescription)")
            return .failure(.dataFormatError("Encoding error: \(error.localizedDescription)"))
        }

        var request = createConfiguredURLRequest(for: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = requestBody

        return await performRequest(
            request,
            method: method,
            url: url,
            successStatusCodes: successStatusCodes
        )
    }

    func sendRawJsonResponse(
        _ url: URL,
        method: String = "POST",
        rawJson: String,
        successStatusCodes: Set<Int> = [200, 201, 202]
    ) async -> Result<HTTPResponseData, ServerError> {
        guard let requestBody = rawJson.data(using: .utf8) else {
            return .failure(.dataFormatError("Unable to encode raw JSON body"))
        }

        var request = createConfiguredURLRequest(for: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = requestBody

        return await performRequest(
            request,
            method: method,
            url: url,
            successStatusCodes: successStatusCodes
        )
    }

    func sendBinaryDataResponse(
        _ url: URL,
        method: String = "POST",
        body: Data,
        contentType: String,
        successStatusCodes: Set<Int> = [200, 201, 202]
    ) async -> Result<HTTPResponseData, ServerError> {
        var request = createConfiguredURLRequest(for: url)
        request.httpMethod = method
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        return await performRequest(
            request,
            method: method,
            url: url,
            successStatusCodes: successStatusCodes
        )
    }

    private func performRequest(
        _ request: URLRequest,
        method: String,
        url: URL,
        successStatusCodes: Set<Int>
    ) async -> Result<HTTPResponseData, ServerError> {
        await withSpan("HTTP \(method) \(url.path)") { span in
            span.attributes["http.method"] = method
            span.attributes["http.url"] = url.absoluteString

            var request = request
            let requestID = stampClientRequestID(on: &request, span: span)

            let requestURLHost = url.host ?? "<none>"
            let requestHostHeader = request.value(forHTTPHeaderField: "Host") ?? "<default>"
            let logicalServer = "\(serverHostname):\(serverPort)"
            let proxyState = serverProxyHost != nil && apiKey != nil ? "enabled" : "disabled"
            let routingMessage =
                "HTTP \(method) \(url.path) request_id=\(requestID) routing: URL host=\(requestURLHost), "
                + "Host header=\(requestHostHeader), logical server=\(logicalServer), "
                + "proxy=\(proxyState)"
            logger.trace("\(routingMessage)")

            let responseResult = await executeRequest(request, url: url)
            switch responseResult {
            case .failure(let error):
                span.recordError(error)
                logger.error(
                    "HTTP \(method) \(url.path) failed: \(error.localizedDescription)"
                )
                return .failure(error)

            case .success(let response):
                span.attributes["http.status_code"] = response.statusCode
                let responseURL = response.responseURL?.absoluteString ?? url.absoluteString
                let responseMessage =
                    "HTTP \(method) \(url.path) -> \(response.statusCode) (\(response.data.count) bytes); "
                    + "final URL: \(responseURL); \(response.responseDiagnostics)"
                logger.trace("\(responseMessage)")

                guard successStatusCodes.contains(response.statusCode) else {
                    let error = serverError(for: response)
                    span.recordError(error)
                    let errorMessage =
                        "HTTP \(response.statusCode) from \(responseURL): \(error.localizedDescription); "
                        + "\(response.responseDiagnostics); response body: \(responseBodyPreview(response.data))"
                    logger.error("\(errorMessage)")
                    return .failure(error)
                }

                return .success(response)
            }
        }
    }

    /// Tag a request with a fresh client request id (sent to the server and recorded on the
    /// span) so one request can be followed across the client log, server log and trace.
    private func stampClientRequestID(on request: inout URLRequest, span: any Span) -> String {
        let requestID = UUID().uuidString.lowercased()
        request.setValue(requestID, forHTTPHeaderField: "X-Creature-Client-Request-ID")
        span.attributes["creature.client_request_id"] = requestID
        return requestID
    }

    /// GET `path`, streaming the body to a temporary file instead of memory — for downloads too
    /// big to buffer, like a 17-channel source WAV. On success the caller owns the file. On
    /// failure the file is already deleted and the error carries the server's message, exactly
    /// like `fetchDataResponse`.
    func downloadFileResponse(path: String) async -> Result<HTTPFileResponse, ServerError> {
        guard let url = makeURL(path) else {
            return .failure(.serverError("unable to make base URL"))
        }
        logger.trace("Using URL: \(url)")

        var baseRequest = createConfiguredURLRequest(for: url)
        baseRequest.cachePolicy = .reloadIgnoringLocalCacheData

        return await withSpan("HTTP GET \(url.path) (download)") { span in
            span.attributes["http.method"] = "GET"
            span.attributes["http.url"] = url.absoluteString
            var request = baseRequest
            let requestID = stampClientRequestID(on: &request, span: span)
            logger.trace("HTTP GET \(url.path) request_id=\(requestID) downloading to a file")

            let fileURL: URL
            let httpResponse: HTTPURLResponse
            do {
                let (downloaded, response) = try await httpFileLoader(request)
                guard let http = response as? HTTPURLResponse else {
                    try? FileManager.default.removeItem(at: downloaded)
                    logger.error("Invalid response from \(url)")
                    return .failure(.serverError("Invalid response from \(url)"))
                }
                fileURL = downloaded
                httpResponse = http
            } catch {
                let failure = ServerError.communicationError(
                    "Request error: \(error.localizedDescription)")
                span.recordError(failure)
                logger.error("HTTP GET \(url.path) failed: \(error.localizedDescription)")
                return .failure(failure)
            }

            span.attributes["http.status_code"] = httpResponse.statusCode
            let contentDisposition = httpResponse.value(forHTTPHeaderField: "Content-Disposition")

            guard httpResponse.statusCode == 200 else {
                // An error body is a small StatusDTO; read only a bounded prefix in case a
                // misbehaving intermediary sends something huge.
                let body =
                    (try? FileHandle(forReadingFrom: fileURL).read(upToCount: 64 * 1024)) ?? nil
                try? FileManager.default.removeItem(at: fileURL)
                let response = HTTPResponseData(
                    data: body ?? Data(),
                    statusCode: httpResponse.statusCode,
                    contentDisposition: contentDisposition,
                    responseURL: httpResponse.url,
                    responseDiagnostics: responseDiagnostics(for: httpResponse)
                )
                let error = serverError(for: response)
                span.recordError(error)
                let errorMessage =
                    "HTTP \(httpResponse.statusCode) from \(url): \(error.localizedDescription); "
                    + "\(response.responseDiagnostics); response body: "
                    + "\(responseBodyPreview(response.data))"
                logger.error("\(errorMessage)")
                return .failure(error)
            }

            logger.trace("HTTP GET \(url.path) -> 200, saved to \(fileURL.path)")
            return .success(
                HTTPFileResponse(fileURL: fileURL, contentDisposition: contentDisposition))
        }
    }

    private func executeRequest(
        _ request: URLRequest,
        url: URL
    ) async -> Result<HTTPResponseData, ServerError> {
        do {
            let (data, response) = try await httpDataLoader(request)

            guard let httpResponse = response as? HTTPURLResponse else {
                logger.error("Invalid response from \(url)")
                return .failure(.serverError("Invalid response from \(url)"))
            }

            return .success(
                HTTPResponseData(
                    data: data,
                    statusCode: httpResponse.statusCode,
                    contentDisposition: httpResponse.value(
                        forHTTPHeaderField: "Content-Disposition"),
                    responseURL: httpResponse.url,
                    responseDiagnostics: responseDiagnostics(for: httpResponse)
                )
            )
        } catch {
            return .failure(.communicationError("Request error: \(error.localizedDescription)"))
        }
    }

    func decodeResponse<T: Decodable>(
        _ data: Data,
        returnType: T.Type
    ) -> Result<T, ServerError> {
        do {
            let result = try makeJSONDecoder().decode(T.self, from: data)
            return .success(result)
        } catch {
            let message = decodingErrorMessage(error)
            logger.error("\(message)")
            return .failure(.serverError(message))
        }
    }

    private func serverError(for response: HTTPResponseData) -> ServerError {
        let status = try? makeJSONDecoder().decode(StatusDTO.self, from: response.data)
        let message = status?.message

        switch response.statusCode {
        case 400, 422:
            return .dataFormatError(message ?? "Data format error")
        case 404:
            return .notFound(message ?? "Resource not found")
        case 409:
            return .conflict(message ?? "Request conflicts with current server state")
        case 501:
            return .notImplemented(message ?? "Not implemented")
        case 500...599:
            return .serverError(message ?? "Server error")
        default:
            return .serverError(message ?? "Unexpected status code \(response.statusCode)")
        }
    }

    /// Keep failed-response diagnostics useful without dumping arbitrarily large payloads into
    /// the log. This intentionally excludes request headers (including API keys).
    private func responseBodyPreview(_ data: Data) -> String {
        guard !data.isEmpty else { return "<empty>" }
        let limit = 2_048
        guard let text = String(data: data.prefix(limit), encoding: .utf8) else {
            return "<non-UTF8 body, \(data.count) bytes>"
        }
        let normalized = text.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        return data.count > limit ? "\(normalized)… [truncated]" : normalized
    }

    /// Capture only routing and correlation headers useful for diagnosing an intermediate
    /// proxy or stale server instance. Authentication and cookie headers are intentionally
    /// excluded.
    private func responseDiagnostics(for response: HTTPURLResponse) -> String {
        let names = [
            "Date", "Server", "Via", "Location", "X-Request-ID", "X-Correlation-ID", "Trace-Id",
            "traceparent",
        ]
        let values = names.compactMap { name -> String? in
            guard let value = response.value(forHTTPHeaderField: name) else { return nil }
            return "\(name)=\(value)"
        }
        return values.isEmpty
            ? "response headers: <none>" : "response headers: \(values.joined(separator: ", "))"
    }

    func makeJSONDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private func decodingErrorMessage(_ error: Error) -> String {
        guard let decodingError = error as? DecodingError else {
            return "Decoding error: \(error.localizedDescription)"
        }

        switch decodingError {
        case .typeMismatch(let type, let context):
            return
                "Decoding error: Type mismatch for type \(type): \(context.debugDescription) - coding path: \(context.codingPath)"
        case .valueNotFound(let type, let context):
            return
                "Decoding error: Value not found for type \(type): \(context.debugDescription) - coding path: \(context.codingPath)"
        case .keyNotFound(let key, let context):
            return
                "Decoding error: Key '\(key.stringValue)' not found: \(context.debugDescription) - coding path: \(context.codingPath)"
        case .dataCorrupted(let context):
            return
                "Decoding error: Data corrupted: \(context.debugDescription) - coding path: \(context.codingPath)"
        @unknown default:
            return "Decoding error: Unknown decoding error."
        }
    }

}

/// Injector for W3C Trace Context propagation into HTTP header dictionaries.
private struct HTTPHeadersInjector: Instrumentation.Injector {
    typealias Carrier = [String: String]

    func inject(_ value: String, forKey key: String, into carrier: inout [String: String]) {
        carrier[key] = value
    }
}
