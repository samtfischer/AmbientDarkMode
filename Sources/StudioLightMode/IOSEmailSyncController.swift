import Foundation

enum EmailDeliveryMethod: String, CaseIterable, Identifiable, Sendable {
    case smtp
    case appleMail

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .smtp:
            return "Direct SMTP (iCloud)"
        case .appleMail:
            return "Apple Mail (Mail.app)"
        }
    }
}

struct IOSEmailSyncConfig: Sendable {
    let deliveryMethod: EmailDeliveryMethod
    let fromEmail: String
    let toEmail: String
    let smtpHost: String
    let smtpPort: Int
    let smtpUsername: String
    let smtpPassword: String
    let subjectPrefix: String

    var effectiveFromEmail: String {
        Self.sanitizeHeaderValue(fromEmail)
    }

    var effectiveToEmail: String {
        let sanitized = Self.sanitizeHeaderValue(toEmail)
        return sanitized.isEmpty ? effectiveFromEmail : sanitized
    }

    var effectiveUsername: String {
        let sanitized = Self.sanitizeHeaderValue(smtpUsername)
        return sanitized.isEmpty ? effectiveFromEmail : sanitized
    }

    var effectivePrefix: String {
        let sanitized = Self.sanitizeHeaderValue(subjectPrefix)
        return sanitized.isEmpty ? "[AmbientDarkMode]" : sanitized
    }

    func subject(forDarkMode enabled: Bool) -> String {
        "\(effectivePrefix) \(enabled ? "Dark" : "Light")"
    }

    private static func sanitizeHeaderValue(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum IOSEmailSyncError: LocalizedError, Sendable {
    case invalidConfiguration(String)
    case processFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidConfiguration(let message), .processFailed(let message):
            return message
        }
    }
}

final class IOSEmailSyncController: Sendable {
    func sendTrigger(darkMode: Bool, config: IOSEmailSyncConfig) async -> Result<String, IOSEmailSyncError> {
        switch config.deliveryMethod {
        case .smtp:
            return await sendViaSMTP(darkMode: darkMode, config: config)
        case .appleMail:
            return await sendViaAppleMail(darkMode: darkMode, config: config)
        }
    }

    private func sendViaSMTP(darkMode: Bool, config: IOSEmailSyncConfig) async -> Result<String, IOSEmailSyncError> {
        let from = config.effectiveFromEmail
        let to = config.effectiveToEmail
        let host = config.smtpHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let username = config.effectiveUsername
        let password = config.smtpPassword

        guard from.contains("@") else {
            return .failure(.invalidConfiguration("Enter a valid sender iCloud email."))
        }
        guard to.contains("@") else {
            return .failure(.invalidConfiguration("Enter a valid recipient email."))
        }
        guard !host.isEmpty else {
            return .failure(.invalidConfiguration("Enter an SMTP host (e.g. smtp.mail.me.com)."))
        }
        guard (1...65535).contains(config.smtpPort) else {
            return .failure(.invalidConfiguration("SMTP port must be between 1 and 65535."))
        }
        guard !username.isEmpty else {
            return .failure(.invalidConfiguration("Enter an SMTP username or sender email."))
        }
        guard !password.isEmpty else {
            return .failure(.invalidConfiguration("Enter an iCloud app-specific password."))
        }

        let modeLabel = darkMode ? "Dark" : "Light"
        let subject = config.subject(forDarkMode: darkMode)
        let rfcDate = Self.rfc2822DateString(from: Date())
        let isoTimestamp = ISO8601DateFormatter().string(from: Date())
        let messageID = "<\(UUID().uuidString)@ambientdarkmode.local>"

        let emailContent = [
            "From: <\(from)>",
            "To: <\(to)>",
            "Subject: \(subject)",
            "Date: \(rfcDate)",
            "Message-ID: \(messageID)",
            "MIME-Version: 1.0",
            "Content-Type: text/plain; charset=utf-8",
            "X-Ambient-Dark-Mode: \(modeLabel)",
            "",
            "Ambient Dark Mode switched macOS appearance to \(modeLabel) at \(isoTimestamp).",
            "",
        ].joined(separator: "\r\n")

        let scheme = config.smtpPort == 465 ? "smtps" : "smtp"
        let urlString = "\(scheme)://\(host):\(config.smtpPort)"
        let curlUserLine = "user = \"\(Self.escapeCurlConfigValue(username)):\(Self.escapeCurlConfigValue(password))\"\n"

        return await Task.detached(priority: .utility) {
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("adm-trigger-\(UUID().uuidString).eml")
            defer { try? FileManager.default.removeItem(at: tempURL) }

            do {
                try Data(emailContent.utf8).write(to: tempURL, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tempURL.path)
            } catch {
                return .failure(.processFailed("Failed to prepare email payload: \(error.localizedDescription)"))
            }

            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            process.arguments = [
                "--silent",
                "--show-error",
                "--fail",
                "--max-time", "20",
                "--url", urlString,
                "--ssl-reqd",
                "--mail-from", from,
                "--mail-rcpt", to,
                "--upload-file", tempURL.path,
                "--config", "-",
            ]

            let inputPipe = Pipe()
            let errorPipe = Pipe()
            process.standardInput = inputPipe
            process.standardOutput = Pipe()
            process.standardError = errorPipe

            do {
                try process.run()
                inputPipe.fileHandleForWriting.write(Data(curlUserLine.utf8))
                try? inputPipe.fileHandleForWriting.close()
                process.waitUntilExit()
            } catch {
                return .failure(.processFailed("Failed to launch curl: \(error.localizedDescription)"))
            }

            guard process.terminationStatus == 0 else {
                let errData = errorPipe.fileHandleForReading.readDataToEndOfFile()
                let errMsg = String(data: errData, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let summary = (errMsg?.isEmpty == false ? errMsg! : "curl exited with status \(process.terminationStatus)")
                return .failure(.processFailed(summary))
            }

            return .success(modeLabel)
        }.value
    }

    private func sendViaAppleMail(darkMode: Bool, config: IOSEmailSyncConfig) async -> Result<String, IOSEmailSyncError> {
        let to = config.effectiveToEmail
        let from = config.effectiveFromEmail

        guard to.contains("@") else {
            return .failure(.invalidConfiguration("Enter a valid recipient email."))
        }

        let modeLabel = darkMode ? "Dark" : "Light"
        let subject = config.subject(forDarkMode: darkMode)
        let isoTimestamp = ISO8601DateFormatter().string(from: Date())
        let body = "Ambient Dark Mode switched macOS appearance to \(modeLabel) at \(isoTimestamp)."

        let script = """
        on run argv
            set toAddr to item 1 of argv
            set fromAddr to item 2 of argv
            set subj to item 3 of argv
            set bodyText to item 4 of argv
            tell application "Mail"
                set newMsg to make new outgoing message with properties {subject:subj, content:bodyText, visible:false}
                tell newMsg
                    make new to recipient at end of to recipients with properties {address:toAddr}
                    if fromAddr is not "" then
                        set sender to fromAddr
                    end if
                end tell
                send newMsg
            end tell
        end run
        """

        return await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", script, to, from, subject, body]

            let errorPipe = Pipe()
            process.standardOutput = Pipe()
            process.standardError = errorPipe

            do {
                try process.run()
                process.waitUntilExit()
            } catch {
                return .failure(.processFailed("Failed to launch osascript: \(error.localizedDescription)"))
            }

            guard process.terminationStatus == 0 else {
                let errData = errorPipe.fileHandleForReading.readDataToEndOfFile()
                let errMsg = String(data: errData, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let summary = (errMsg?.isEmpty == false ? errMsg! : "Mail automation exited with status \(process.terminationStatus)")
                return .failure(.processFailed(summary))
            }

            return .success(modeLabel)
        }.value
    }

    private static func escapeCurlConfigValue(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    private static func rfc2822DateString(from date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        return formatter.string(from: date)
    }
}
