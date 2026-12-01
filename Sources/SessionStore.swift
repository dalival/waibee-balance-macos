import Foundation
import Security

struct SessionCookie: Codable, Equatable {
    let name: String
    let value: String
    let path: String
    let expires: Date?

    private init(name: String, value: String, path: String = "/", expires: Date? = nil) {
        self.name = name
        self.value = value
        self.path = path
        self.expires = expires
    }

    init?(_ cookie: HTTPCookie) {
        let domain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        guard domain == "app.waibee.com" || domain == "waibee.com" else { return nil }
        self.init(name: cookie.name, value: cookie.value, path: cookie.path, expires: cookie.expiresDate)
    }

    var httpCookie: HTTPCookie? {
        if let expires, expires <= Date() { return nil }
        var properties: [HTTPCookiePropertyKey: Any] = [
            .domain: "app.waibee.com", .path: path, .name: name, .value: value, .secure: "TRUE"
        ]
        if let expires { properties[.expires] = expires }
        return HTTPCookie(properties: properties)
    }

    static func fromHeader(_ input: String) throws -> [SessionCookie] {
        var header = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if header.lowercased().hasPrefix("cookie:") { header.removeFirst(7) }
        guard !header.isEmpty, header.utf8.count <= 32_768,
              header.rangeOfCharacter(from: .controlCharacters) == nil else { throw StoreError.badInput }
        let names = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789!#$%&'*+-.^_|\u{60}~")
        return try header.components(separatedBy: ";").map { part in
            let pair = part.trimmingCharacters(in: .whitespaces)
            guard let equal = pair.firstIndex(of: "=") else { throw StoreError.badInput }
            let name = String(pair[..<equal])
            let value = String(pair[pair.index(after: equal)...])
            guard !name.isEmpty, name.unicodeScalars.allSatisfy(names.contains),
                  value.utf8.allSatisfy({ (33...126).contains($0) })
            else { throw StoreError.badInput }
            return SessionCookie(name: name, value: value)
        }
    }
}

enum StoreError: LocalizedError {
    case badInput
    case keychain(OSStatus)
    var errorDescription: String? {
        switch self {
        case .badInput: return "Paste the Cookie header value from the request to app.waibee.com."
        case .keychain(let status): return "Keychain returned error \(status)."
        }
    }
}

enum SessionStore {
    private static let item: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "local.egor.WaibeeBalance",
        kSecAttrAccount as String: "web-session"
    ]

    static func load() throws -> [SessionCookie] {
        var query = item
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let data = result as? Data else { throw StoreError.keychain(status) }
        return try JSONDecoder().decode([SessionCookie].self, from: data)
    }

    static func save(_ cookies: [SessionCookie]) throws {
        let data = try JSONEncoder().encode(cookies)
        let update = [kSecValueData as String: data]
        var status = SecItemUpdate(item as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var newItem = item
            newItem[kSecValueData as String] = data
            newItem[kSecAttrLabel as String] = "Waibee Balance"
            newItem[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(newItem as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw StoreError.keychain(status) }
    }

    static func delete() throws {
        let status = SecItemDelete(item as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw StoreError.keychain(status) }
    }
}
