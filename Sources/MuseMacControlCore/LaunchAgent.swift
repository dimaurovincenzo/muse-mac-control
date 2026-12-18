import Foundation

public struct LaunchAgentSpec: Sendable, Equatable {
    public var label: String
    public var programArguments: [String]
    public var runAtLoad: Bool
}

public enum LaunchAgentError: Error, Equatable, CustomStringConvertible {
    case invalidLabel
    case invalidExecutable
    case invalidPlist

    public var description: String {
        switch self {
        case .invalidLabel:
            return "launch agent label is invalid"
        case .invalidExecutable:
            return "launch agent executable is invalid"
        case .invalidPlist:
            return "launch agent plist is invalid"
        }
    }
}

public enum LaunchAgentPlist {
    /// Menu-bar login item: the executable is started with no arguments.
    /// `LSUIElement` keeps it out of the Dock. `--run-daemon` is not used here.
    public static func make(label: String, executable: String) throws -> Data {
        guard validLabel(label) else { throw LaunchAgentError.invalidLabel }
        guard executable.hasPrefix("/"), !executable.contains("\0") else {
            throw LaunchAgentError.invalidExecutable
        }
        let object: [String: Any] = [
            "Label": label,
            "ProgramArguments": [executable],
            "RunAtLoad": true,
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: object, format: .xml, options: 0)
        _ = try validate(data)
        return data
    }

    public static func validate(_ data: Data) throws -> LaunchAgentSpec {
        var format = PropertyListSerialization.PropertyListFormat.xml
        guard let object = try? PropertyListSerialization.propertyList(
            from: data,
            options: [],
            format: &format
        ) as? [String: Any] else {
            throw LaunchAgentError.invalidPlist
        }
        guard let label = object["Label"] as? String, validLabel(label) else {
            throw LaunchAgentError.invalidPlist
        }
        guard let arguments = object["ProgramArguments"] as? [String],
              let executable = arguments.first,
              arguments == [executable],
              executable.hasPrefix("/") else {
            throw LaunchAgentError.invalidPlist
        }
        guard object["RunAtLoad"] as? Bool == true else { throw LaunchAgentError.invalidPlist }
        return LaunchAgentSpec(label: label, programArguments: arguments, runAtLoad: true)
    }
}

public enum LaunchAgentFiles {
    public static func url(directory: URL, label: String) -> URL {
        directory.appendingPathComponent(label).appendingPathExtension("plist")
    }

    public static func isInstalled(directory: URL, label: String) -> Bool {
        FileManager.default.fileExists(atPath: url(directory: directory, label: label).path)
    }

    public static func install(_ data: Data, directory: URL, label: String) throws {
        _ = try LaunchAgentPlist.validate(data)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: url(directory: directory, label: label), options: .atomic)
    }

    public static func remove(directory: URL, label: String) throws {
        let destination = url(directory: directory, label: label)
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
    }
}

private func validLabel(_ label: String) -> Bool {
    guard !label.isEmpty, !label.contains("/"), !label.contains("\0") else { return false }
    return label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }
}
