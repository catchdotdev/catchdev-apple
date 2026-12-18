import Foundation

/// What the server said when it accepted a report.
struct ReportAck: Equatable {
    /// The server's id for the report — empty when the body carried none.
    let id: String
    /// How many of the report's attachment references the server found in R2 and stored —
    /// counted across every POST of the report, because a replay under the same `reportId`
    /// keeps what earlier POSTs stored. `nil` when the response doesn't say, which is what a
    /// backend from before the field existed sends.
    let storedAttachments: Int?
}

/// Builds and sends the `multipart/form-data` request for a feedback report.
/// Foundation-only (URLSession), so it compiles and unit-tests on any platform.
final class FeedbackClient {
    private let session: URLSession
    private let boundaryProvider: () -> String

    init(
        session: URLSession = Transport.session,
        boundaryProvider: @escaping () -> String = { "catchdev-\(UUID().uuidString)" }
    ) {
        self.session = session
        self.boundaryProvider = boundaryProvider
    }

    /// Construct the request without sending it (exposed for unit tests).
    func makeRequest(report: FeedbackReport, configuration: Configuration) -> URLRequest {
        var form = MultipartFormData(boundary: boundaryProvider())
        form.addField(name: "message", value: FeedbackReport.capped(report.message))
        form.addField(name: "type", value: report.type.rawValue)
        report.severity.map { form.addField(name: "severity", value: $0.rawValue) }
        report.area.map { form.addField(name: "area", value: $0) }
        report.attachmentsJSONString.map { form.addField(name: "attachments", value: $0) }
        report.email.map { form.addField(name: "email", value: $0) }
        report.userId.map { form.addField(name: "userId", value: $0) }
        report.appVersion.map { form.addField(name: "appVersion", value: $0) }
        report.appBuild.map { form.addField(name: "appBuild", value: $0) }
        report.osVersion.map { form.addField(name: "osVersion", value: $0) }
        report.device.map { form.addField(name: "device", value: $0) }
        report.platform.map { form.addField(name: "platform", value: $0) }
        report.environment.map { form.addField(name: "environment", value: $0) }
        report.screenName.map { form.addField(name: "screenName", value: $0) }
        report.locale.map { form.addField(name: "locale", value: $0) }
        report.timezone.map { form.addField(name: "timezone", value: $0) }
        form.addField(name: "sdk", value: report.sdk)
        form.addField(name: "sdkVersion", value: report.sdkVersion)
        form.addField(name: "time", value: report.time)
        form.addField(name: "reportId", value: report.reportId)
        report.traceId.map { form.addField(name: "traceId", value: $0) }
        report.metaJSONString.map { form.addField(name: "meta", value: $0) }
        if let image = report.imageData {
            form.addFile(
                name: "screenshot",
                filename: "screenshot.jpg",
                contentType: report.imageContentType,
                data: image
            )
        }

        let url = configuration.endpoint.appendingPathComponent("api/v1/feedback/report")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(configuration.apiKey, forHTTPHeaderField: "x-access-token")
        request.setValue(form.contentTypeHeader, forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: catchDevInternalHeader)
        request.httpBody = form.encoded()
        return request
    }

    func send(
        _ report: FeedbackReport,
        configuration: Configuration,
        completion: @escaping (Result<ReportAck, Error>) -> Void
    ) {
        let request = makeRequest(report: report, configuration: configuration)
        // `start` already refuses such an endpoint. Checked again here, where the request leaves,
        // so the access key can't go out in the clear whatever built the configuration.
        guard let url = request.url, TransportSecurity.allows(url) else {
            completion(.failure(CatchDevError.transport(InsecureURLError())))
            return
        }
        perform(request, retriesRemaining: 1, completion: completion)
    }

    private func perform(
        _ request: URLRequest,
        retriesRemaining: Int,
        completion: @escaping (Result<ReportAck, Error>) -> Void
    ) {
        let task = session.dataTask(with: request) { [weak self] data, response, error in
            if let error = error {
                if retriesRemaining > 0 {
                    self?.perform(request, retriesRemaining: retriesRemaining - 1, completion: completion)
                } else {
                    completion(.failure(CatchDevError.transport(error)))
                }
                return
            }

            // A redirect is not followed (see `RedirectRefusal`), so a 3xx arrives here as the
            // answer and fails like any other status that isn't a 2xx.
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else {
                completion(.failure(TooManyRequests.failure(for: response)))
                return
            }

            let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            completion(.success(ReportAck(
                id: json?["id"] as? String ?? "",
                storedAttachments: json?["attachments"] as? Int
            )))
        }
        task.resume()
    }
}
