import Foundation

struct ConnectionStatus: Equatable {
    var available: Bool?
    var privateRoute = false
    var restricted = false

    static func tailnetAddress(_ bytes: [UInt8]) -> Bool {
        if bytes.count == 4 { return bytes[0] == 100 && (64...127).contains(bytes[1]) }
        return bytes.count == 16 && bytes.starts(with: [0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0])
    }

    static func usesTailnet(_ host: String?) -> Bool {
        guard let host else { return false }
        let bytes = host.split(separator: ".").compactMap { UInt8($0) }
        return host.hasSuffix(".ts.net") || (bytes.count == 4 && tailnetAddress(bytes)) ||
            host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).hasPrefix("fd7a:115c:a1e0:")
    }

    func message(tailnet: Bool, failure: Error?) -> String {
        if restricted { return "Network access is restricted. Check mobile data and local network permissions." }
        if available == false { return "No network connection. Check Airplane Mode, Wi-Fi or mobile data." }
        if let failure {
            guard let urlError = failure as? URLError else { return "Plex Open Web: " + failure.localizedDescription }
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
                return "Network unavailable or interrupted. Check Wi-Fi or mobile data."
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .timedOut:
                if !tailnet { return "Network available, but Plex Open Web did not respond. Check the server address." }
                if privateRoute { return "A private route is available, but Plex Open Web did not respond." }
            default: return urlError.localizedDescription
            }
        }
        if tailnet && !privateRoute { return "No Tailscale route detected. Check Tailscale before reconnecting." }
        if available == true { return "Network available. Reconnect when you're ready." }
        return "Offline. Reconnect when your server is available."
    }
}
