import Foundation
import Security
import SystemConfiguration

public enum PermissionError: Error { case denied, busy }

public enum NetworkAuthorization {
    public static func withLockedPreferences(_ body: (SCPreferences) throws -> Void) throws {
        var token: AuthorizationRef?
        guard AuthorizationCreate(nil, nil, [], &token) == errAuthorizationSuccess, let token else {
            throw PermissionError.denied
        }
        defer { AuthorizationFree(token, []) }
        guard let prefs = SCPreferencesCreateWithAuthorization(nil, "Mac Rewind" as CFString, nil, token) else {
            throw PermissionError.denied
        }
        guard SCPreferencesLock(prefs, false) else {
            throw SCError() == kSCStatusPrefsBusy ? PermissionError.busy : PermissionError.denied
        }
        defer { SCPreferencesUnlock(prefs) }
        try body(prefs)
    }
}
