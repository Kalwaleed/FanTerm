import Foundation
import Security

/// The signature that a client must have: the FanTerm app, from the same Apple developer team as this helper.
/// macOS checks it for the sender of each message. A check of a connected socket is not sufficient, because
/// another program can keep a copy of the socket and then start the signed app in the process that connected.
public enum ClientSignature {
    /// nil when this helper has no developer signature. It must then accept nobody.
    public static func rule(app identifier: String) -> String? { ownTeam().flatMap { rule(app: identifier, team: $0) } }

    /// Apple's Developer ID rule, with one app and one team.
    static func rule(app identifier: String, team: String) -> String? {
        // Both go into the text of the rule, so only these characters are permitted.
        let plain = { (s: String) in
            !s.isEmpty && s.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 46 }
        }
        guard plain(identifier), plain(team) else { return nil }
        return """
        anchor apple generic and identifier "\(identifier)" \
        and certificate 1[field.1.2.840.113635.100.6.2.6] exists \
        and certificate leaf[field.1.2.840.113635.100.6.1.13] exists \
        and certificate leaf[subject.OU] = "\(team)"
        """
    }

    private static func ownTeam() -> String? {
        var code: SecCode?, file: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &file) == errSecSuccess, let file,
              SecCodeCopySigningInformation(file, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess
        else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }
}
