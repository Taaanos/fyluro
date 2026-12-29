import Foundation

public enum LibraryPathNormalizer: Sendable {
    private static let posixLocale = Locale(identifier: "en_US_POSIX")

    public static func standardizedPath(_ path: String) -> String {
        URL(fileURLWithPath: path, isDirectory: false).standardizedFileURL.path
    }

    public static func normalizedComponent(_ value: String) -> String {
        value
            .precomposedStringWithCanonicalMapping
            .folding(options: [.caseInsensitive], locale: posixLocale)
    }

    public static func caseInsensitiveLookupKey(_ path: String) -> String {
        normalizedComponent(standardizedPath(path))
    }

    public static func strippingPrivatePrefix(_ components: [String]) -> [String] {
        // KI-16: macOS Foundation strips /private inconsistently between /var, /tmp, and /private/...
        if components.count >= 2, components[0] == "/", components[1] == "private" {
            return ["/"] + Array(components.dropFirst(2))
        }
        return components
    }

    public static func relativePath(of path: String, under root: String) -> String? {
        guard !path.isEmpty, !root.isEmpty else {
            return nil
        }

        let pathComponents = strippingPrivatePrefix(
            URL(fileURLWithPath: path, isDirectory: false).standardized.pathComponents
        )
        let rootComponents = strippingPrivatePrefix(
            URL(fileURLWithPath: root, isDirectory: true).standardized.pathComponents
        )

        guard !rootComponents.isEmpty, pathComponents.count > rootComponents.count else {
            return nil
        }

        for index in 0..<rootComponents.count {
            if normalizedComponent(pathComponents[index]) != normalizedComponent(rootComponents[index]) {
                return nil
            }
        }

        let relativeComponents = Array(pathComponents.dropFirst(rootComponents.count))
        guard !relativeComponents.isEmpty else {
            return nil
        }
        for component in relativeComponents {
            if component.isEmpty || component == "." || component == ".." {
                return nil
            }
        }

        return relativeComponents.joined(separator: "/")
    }
}
