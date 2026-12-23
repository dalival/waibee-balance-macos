import Foundation

enum BalanceError: LocalizedError {
    case signIn, forbidden, noGroup, invalidReply
    case http(Int, retryAfter: Date?)

    var isExpired: Bool {
        if case .signIn = self { return true }
        return false
    }

    var errorDescription: String? {
        switch self {
        case .signIn: return "Your Waibee session has expired. Sign in again."
        case .forbidden: return "Waibee denied access to your personal balance."
        case .noGroup: return "Select an active group in your Waibee account."
        case .invalidReply: return "Waibee returned an unexpected response."
        case .http(let code, _): return "Waibee returned HTTP \(code)."
        }
    }
}

struct Balance: Decodable {
    let amount: Decimal
    let currency: String

    private enum CodingKeys: String, CodingKey { case amount, currency }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        if let text = try? fields.decode(String.self, forKey: .amount) {
            guard text.range(of: #"^-?[0-9]+(\.[0-9]+)?$"#, options: .regularExpression) != nil,
                  let value = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX"))
            else { throw BalanceError.invalidReply }
            amount = value
        } else {
            amount = try fields.decode(Decimal.self, forKey: .amount)
        }
        currency = try fields.decodeIfPresent(String.self, forKey: .currency) ?? "USD"
        guard !amount.isNaN, currency.utf8.count == 3,
              currency.utf8.allSatisfy({ (65...90).contains($0) })
        else { throw BalanceError.invalidReply }
    }

    var display: String {
        let format = NumberFormatter()
        format.locale = Locale(identifier: "en_US")
        format.numberStyle = .currency
        format.currencyCode = currency
        format.minimumFractionDigits = 2
        format.maximumFractionDigits = 2
        let value = NSDecimalNumber(decimal: amount)
        return format.string(from: value) ?? "\(value) \(currency)"
    }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

final class BalanceAPI {
    static let profileURL = URL(string: "https://app.waibee.com/api/v1/users/me")!
    private let session: URLSession
    private let jar: HTTPCookieStorage

    init(cookies: [SessionCookie], configuration: URLSessionConfiguration = .ephemeral) {
        // Ephemeral configurations each own an in-memory cookie jar.
        jar = configuration.httpCookieStorage!
        for cookie in cookies {
            if let value = cookie.httpCookie { jar.setCookie(value) }
        }
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.httpCookieAcceptPolicy = .always
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 25
        session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    var cookies: [SessionCookie] {
        (jar.cookies ?? []).compactMap(SessionCookie.init).sorted {
            ($0.name, $0.path) < ($1.name, $1.path)
        }
    }

    func personalBalance() async throws -> Balance {
        do {
            return try await fetchBalance()
        } catch where Self.isTransient(error) && !cookies.isEmpty {
            try await Task.sleep(for: .seconds(5))
            return try await fetchBalance()
        }
    }

    private static func isTransient(_ error: Error) -> Bool {
        if case BalanceError.http(let status, let deadline) = error {
            return (500...599).contains(status) && (deadline?.timeIntervalSinceNow ?? 0) <= 5
        }
        guard let networkError = error as? URLError else { return false }
        switch networkError.code {
        case .timedOut, .networkConnectionLost, .notConnectedToInternet,
             .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
            return true
        default:
            return false
        }
    }

    static func retryAfter(_ response: HTTPURLResponse, now: Date = Date()) -> Date? {
        guard [429, 503].contains(response.statusCode),
              let value = response.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespaces)
        else { return nil }
        if let seconds = UInt32(value) { return now.addingTimeInterval(Double(seconds)) }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(secondsFromGMT: 0)
        format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return format.date(from: value)
    }

    private func fetchBalance() async throws -> Balance {
        struct Profile: Decodable {
            let id: UUID
            let active_group_id: UUID?
        }
        let me: Profile = try await get(Self.profileURL)
        guard let group = me.active_group_id else { throw BalanceError.noGroup }
        let base = Self.profileURL.deletingLastPathComponent().deletingLastPathComponent()
        let path = "billing/balances/user/\(me.id.uuidString.lowercased())/group/\(group.uuidString.lowercased())"
        return try await get(base.appendingPathComponent(path))
    }

    private func get<T: Decodable>(_ url: URL) async throws -> T {
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (field, value) in HTTPCookie.requestHeaderFields(with: jar.cookies(for: url) ?? []) {
            request.setValue(value, forHTTPHeaderField: field)
        }
        let (data, reply) = try await session.data(for: request)
        guard let http = reply as? HTTPURLResponse else { throw BalanceError.invalidReply }
        switch http.statusCode {
        case 200:
            guard let result = try? JSONDecoder().decode(T.self, from: data)
            else { throw BalanceError.invalidReply }
            return result
        case 401: throw BalanceError.signIn
        case 403: throw BalanceError.forbidden
        default: throw BalanceError.http(http.statusCode, retryAfter: Self.retryAfter(http))
        }
    }
}
