import Foundation
import Security

struct SessionCookie: Codable, Equatable {
    let name: String
    let value: String
    let path: String
    let expires: Date?

    init?(_ cookie: HTTPCookie) {
        let domain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        guard domain == "app.waibee.com" || domain == "waibee.com" else { return nil }
        name = cookie.name
        value = cookie.value
        path = cookie.path
        expires = cookie.expiresDate
    }

    var httpCookie: HTTPCookie? {
        if let expires, expires <= Date() { return nil }
        var properties: [HTTPCookiePropertyKey: Any] = [
            .domain: "app.waibee.com", .path: path, .name: name, .value: value, .secure: "TRUE"
        ]
        if let expires { properties[.expires] = expires }
        return HTTPCookie(properties: properties)
    }
}

enum StoreError: LocalizedError {
    case keychain(OSStatus)
    var errorDescription: String? {
        switch self {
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
