//
//  ActionRouter.swift
//
//  Single entry point that turns any `ActionConfig` (from a top-bar slot or
//  a recognized gesture shape) into actual behavior and reports a
//  human-readable label for it, suitable for on-screen feedback.
//

import AppKit
import Foundation

/// Routes action configurations to their executors.
enum ActionRouter {

    /// Executes the given action.
    /// - Returns: a short human-readable label describing what ran
    ///   (e.g. `"Mission Control"`, `"Safari"`, `"cmd+shift+4"`), or `nil`
    ///   when the configuration is empty or unknown.
    @discardableResult
    static func dispatch(_ config: ActionConfig) -> String? {
        switch config.kind {
        case .none:
            return nil

        case .preset:
            guard let action = PresetAction(rawValue: config.value) else { return nil }
            PresetActions.run(action)
            return action.displayName

        case .openApp:
            return openApp(config.value)

        case .shortcut:
            guard ShortcutRunner.trigger(config.value) else { return nil }
            return config.value

        case .shell:
            let command = config.value
            guard !command.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            runShell(command)
            let preview = command.prefix(30)
            return L10n.t("Shell: \(preview)", "Komut: \(preview)")
        }
    }

    // MARK: - Open app

    /// Opens an application by bundle id, URL scheme, or display name, and
    /// returns the localized app name for display.
    private static func openApp(_ value: String) -> String? {
        let workspace = NSWorkspace.shared

        // 1. Bundle identifier, e.g. "com.apple.Safari".
        if let url = workspace.urlForApplication(withBundleIdentifier: value) {
            workspace.openApplication(at: url, configuration: openConfiguration)
            return localizedAppName(for: url)
        }

        // 2. URL scheme, e.g. "spotlight:" or "x-apple.systempreferences:".
        if value.contains("://") || value.contains(":"),
           let url = URL(string: value), url.scheme != nil {
            if workspace.open(url) {
                return value
            }
            return nil
        }

        // 3. App name: try standard locations, then NSWorkspace lookup.
        let name = value.hasSuffix(".app") ? String(value.dropLast(4)) : value
        let candidates = [
            URL(fileURLWithPath: "/Applications").appendingPathComponent("\(name).app"),
            URL(fileURLWithPath: "/System/Applications").appendingPathComponent("\(name).app"),
            URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent("Applications/\(name).app"),
        ]
        if let appURL = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
            workspace.openApplication(at: appURL, configuration: openConfiguration)
            return localizedAppName(for: appURL)
        }

        // 4. Last resort: let LaunchServices resolve the name.
        let url = URL(fileURLWithPath: "/Applications/\(name).app")
        if workspace.open(url) {
            return name
        }
        return nil
    }

    private static let openConfiguration: NSWorkspace.OpenConfiguration = {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        return config
    }()

    /// Localized display name for an .app bundle, without the ".app" suffix.
    private static func localizedAppName(for url: URL) -> String {
        let name = FileManager.default.displayName(atPath: url.path)
        if name.hasSuffix(".app") {
            return String(name.dropLast(4))
        }
        return name
    }

    // MARK: - Shell

    /// Runs a user-defined command through a login shell, off the main
    /// thread, and reports failures to the system log.
    private static func runShell(_ command: String) {
        DispatchQueue.global(qos: .userInitiated).async {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/bin/bash")
            task.arguments = ["-lc", command]
            do {
                try task.run()
                task.waitUntilExit()
                if task.terminationStatus != 0 {
                    NSLog("ControlTrackpad: shell command exited with status \(task.terminationStatus)")
                }
            } catch {
                NSLog("ControlTrackpad: shell command failed: \(error.localizedDescription)")
            }
        }
    }
}
