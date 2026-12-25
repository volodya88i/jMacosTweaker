import Foundation
import Security

/// Which build is running, as the kernel knows it. The files of a running app can be swapped, by an update or by another
/// process, so what lies at its path is compared with the running code and never taken for it.
enum OwnCode {
    /// This build's code hash, read once at launch. Nil if the app was already gone from disk by then.
    static let hash: String? = {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        return hash(of: code)
    }()

    static func hash(of code: SecCode) -> String? {
        var file: SecStaticCode?
        var information: CFDictionary?
        guard SecCodeCopyStaticCode(code, [], &file) == errSecSuccess, let file,
              SecCodeCopySigningInformation(file, [], &information) == errSecSuccess,
              let unique = (information as? [String: Any])?[kSecCodeInfoUnique as String] as? Data else { return nil }
        // This much came from a file. It counts only if the running code has the same hash.
        let hash = unique.map { String(format: "%02x", $0) }.joined()
        guard let requirement = requirement(hash), SecCodeCheckValidity(code, [], requirement) == errSecSuccess else { return nil }
        return hash
    }

    enum Copy: Equatable {
        case same
        /// Another build, or nothing.
        case replaced
        /// The right program, but something else in the bundle is not as it was signed.
        case damaged
    }

    /// Compares the bundle at a path with the build that has this hash. Scripts and the helper inside are checked too.
    static func check(bundle: URL, hash: String) -> Copy {
        var file: SecStaticCode?
        guard let requirement = requirement(hash), SecStaticCodeCreateWithPath(bundle as CFURL, [], &file) == errSecSuccess, let file,
              SecStaticCodeCheckValidity(file, SecCSFlags(rawValue: kSecCSDoNotValidateResources), requirement) == errSecSuccess else { return .replaced }
        let everything = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        return SecStaticCodeCheckValidity(file, everything, nil) == errSecSuccess ? .same : .damaged
    }

    private static func requirement(_ hash: String) -> SecRequirement? {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString("cdhash H\"\(hash)\"" as CFString, [], &requirement) == errSecSuccess else { return nil }
        return requirement
    }
}
