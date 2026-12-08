import Foundation

/// What a recording captures.
public enum RecordingSource: String, CaseIterable, Identifiable, Codable, Sendable {
    case microphone, system, both

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .microphone: "Microphone"
        case .system: "Computer audio"
        case .both: "Both"
        }
    }

    public var usesMicrophone: Bool { self != .system }
    public var usesSystemAudio: Bool { self != .microphone }
}

/// The file a recording is saved as.
public enum RecordingFormat: String, CaseIterable, Identifiable, Codable, Sendable {
    case m4a, wav

    public var id: String { rawValue }
    public var fileExtension: String { rawValue }

    public var title: String {
        switch self {
        case .m4a: "M4A (AAC), smaller files"
        case .wav: "WAV, lossless"
        }
    }
}

/// How a new recording is named.
public enum RecordingNameStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    /// "Recording 2026-12-08 14.32"
    case titled
    /// "2026-12-08 14.32"
    case dateOnly

    public var id: String { rawValue }

    public func stem(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm"
        let stamp = formatter.string(from: date)
        switch self {
        case .titled: return "Recording \(stamp)"
        case .dateOnly: return stamp
        }
    }
}

/// What happens when a recording stops.
public enum AfterRecording: String, CaseIterable, Identifiable, Codable, Sendable {
    /// Join the queue and start when it is free.
    case transcribe
    /// Join the queue on hold until the user starts it.
    case wait

    public var id: String { rawValue }
}

/// A key combination that starts or stops a recording from anywhere.
public struct RecordingShortcut: Codable, Equatable, Sendable {
    /// Virtual key code (kVK_*).
    public var keyCode: UInt32
    /// Carbon modifier mask (cmdKey, optionKey, controlKey, shiftKey).
    public var carbonModifiers: UInt32
    /// What the key shows as, e.g. "⌥⌘R".
    public var display: String

    public init(keyCode: UInt32, carbonModifiers: UInt32, display: String) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
        self.display = display
    }
}

/// File names for recordings and the rules for renaming one.
public enum RecordingNaming {
    /// `~/Documents/LiteEcho Recordings`, where recordings go unless the user picks a folder.
    public static var defaultFolder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LiteEcho Recordings", isDirectory: true)
    }

    /// A file in `folder` named after `stem` that clashes with nothing: neither the audio nor its
    /// transcript exists yet. Adds " 2", " 3"… when needed.
    public static func freshURL(stem: String, format: RecordingFormat, in folder: URL,
                                transcriptFolder: URL?, fileManager: FileManager = .default) -> URL {
        var n = 1
        while true {
            let name = n == 1 ? stem : "\(stem) \(n)"
            let audio = folder.appendingPathComponent(name).appendingPathExtension(format.fileExtension)
            let transcript = (transcriptFolder ?? folder).appendingPathComponent(name).appendingPathExtension("html")
            if !fileManager.fileExists(atPath: audio.path), !fileManager.fileExists(atPath: transcript.path) {
                return audio
            }
            n += 1
        }
    }

    public enum RenameProblem: Error, Equatable, Sendable {
        case empty
        case invalidName
        case audioExists(String)
        case transcriptExists(String)
        case usedByAnotherJob(String)
        /// The engine is still reading the audio file, so it can't move yet.
        case busy

        public var message: String {
            switch self {
            case .empty: "Type a name."
            case .invalidName: "A name can’t contain “/” or “:” or start with a dot."
            case .audioExists(let name): "“\(name)” already exists in that folder. Pick another name."
            case .transcriptExists(let name): "A transcript named “\(name)” already exists. Pick another name."
            case .usedByAnotherJob(let name): "Another file in the queue will write “\(name)”. Pick another name."
            case .busy: "LiteEcho is still reading this recording. You can rename it in a moment."
            }
        }
    }

    /// Where an audio file and its transcript go after a rename.
    public struct RenamePlan: Equatable, Sendable {
        public var audio: URL
        public var transcript: URL
    }

    /// Checks a new name for `audio` (without extension) and returns the new paths.
    /// The name must be a plain file name: no folders, so the files stay where they are.
    /// - Parameters:
    ///   - transcriptFolder: where the transcript is written (nil = next to the audio).
    ///   - takenTranscripts: transcripts other jobs will write; the new one must not be one of them.
    public static func planRename(audio: URL, to rawName: String, transcriptFolder: URL?,
                                  takenTranscripts: Set<String> = [],
                                  fileManager: FileManager = .default) -> Result<RenamePlan, RenameProblem> {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return .failure(.empty) }
        guard isPlainFileName(name) else { return .failure(.invalidName) }

        let folder = audio.deletingLastPathComponent().standardizedFileURL
        let ext = audio.pathExtension
        let newAudio = folder.appendingPathComponent(name).appendingPathExtension(ext).standardizedFileURL
        let outFolder = (transcriptFolder ?? folder).standardizedFileURL
        let newTranscript = outFolder.appendingPathComponent(name).appendingPathExtension("html").standardizedFileURL
        // The joined paths must still sit directly in their folders.
        guard newAudio.deletingLastPathComponent().path == folder.path,
              newTranscript.deletingLastPathComponent().path == outFolder.path else {
            return .failure(.invalidName)
        }

        let oldAudio = audio.standardizedFileURL
        let oldTranscript = outFolder.appendingPathComponent(oldAudio.deletingPathExtension().lastPathComponent)
            .appendingPathExtension("html").standardizedFileURL
        // A change of letter case only is the same file on the default (case-insensitive) volume.
        let sameAudio = newAudio.path.lowercased() == oldAudio.path.lowercased()
        let sameTranscript = newTranscript.path.lowercased() == oldTranscript.path.lowercased()

        if !sameAudio, exists(newAudio, fileManager) {
            return .failure(.audioExists(newAudio.lastPathComponent))
        }
        if !sameTranscript, exists(newTranscript, fileManager) {
            return .failure(.transcriptExists(newTranscript.lastPathComponent))
        }
        if takenTranscripts.contains(newTranscript.path.lowercased()), !sameTranscript {
            return .failure(.usedByAnotherJob(newTranscript.lastPathComponent))
        }
        return .success(RenamePlan(audio: newAudio, transcript: newTranscript))
    }

    /// A single path component: no separators, no leading dot, no control characters.
    public static func isPlainFileName(_ name: String) -> Bool {
        guard name.count <= 200, !name.hasPrefix("."), name != "..",
              !name.contains("/"), !name.contains(":") else { return false }
        return !name.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    private static func exists(_ url: URL, _ fm: FileManager) -> Bool {
        // Also counts a dangling symlink as taken.
        fm.fileExists(atPath: url.path) || (try? fm.destinationOfSymbolicLink(atPath: url.path)) != nil
    }
}

/// Keeps a transcript's own references to its audio in step after the audio was renamed.
public enum TranscriptRelink {
    /// Escapes text the way the engine writes it into HTML (Python's `html.escape(quote=True)`).
    public static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#x27;")
    }

    /// The transcript's HTML with the audio path, the file name in its info line and, when it was
    /// the old file name, its title and heading changed to the new audio file.
    public static func relinked(_ html: String, from oldAudio: URL, to newAudio: URL) -> String {
        let oldStem = oldAudio.deletingPathExtension().lastPathComponent
        let newStem = newAudio.deletingPathExtension().lastPathComponent
        var text = html
        let pairs = [
            ("<meta name=\"liteecho:audio\" content=\"\(escape(oldAudio.path))\" />",
             "<meta name=\"liteecho:audio\" content=\"\(escape(newAudio.path))\" />"),
            ("<title>\(escape(oldStem))</title>", "<title>\(escape(newStem))</title>"),
            ("<h1>\(escape(oldStem))</h1>", "<h1>\(escape(newStem))</h1>"),
            ("<p class=\"info\">\(escape(oldAudio.lastPathComponent)) · ",
             "<p class=\"info\">\(escape(newAudio.lastPathComponent)) · "),
        ]
        for (old, new) in pairs {
            if let range = text.range(of: old) { text.replaceSubrange(range, with: new) }
        }
        return text
    }
}
