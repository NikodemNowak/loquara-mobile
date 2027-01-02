import Foundation

/// A question about a language that was spoken but not chosen yet, shown on one surface at a time.
struct ForeignOffer: Codable, Equatable {
    enum Step: String, Codable, Equatable {
        case asking, downloading, reading, done, failed
    }

    enum Surface: String, Codable, Equatable {
        case app, keyboard, liveActivity
    }

    let recordingID: UUID
    /// Existing note replaced after re-transcription, or nil when nothing was recognized.
    let noteID: Int64?
    let createdAt: Date
    let duration: TimeInterval
    /// Code from the catalogue, e.g. "de".
    let code: String
    /// Name as shown inside a sentence, e.g. "German" or "niemiecki".
    let languageName: String
    /// Megabytes to download, 0 when the pack is already installed.
    let downloadMB: Int
    var step = Step.asking
    var percent = 0
    /// Existing localized download failure message while `step == .failed`.
    var failure: String?
    /// Re-transcribed text while `step == .done`.
    var text = ""
    var isCopied = false
    /// Set when iOS suspends the app mid-download so opening the app resumes cleanly.
    var needsResume = false
    var surface = Surface.app
    var expiresAt: Date?

    var questionTitle: String { localized("foreign_question", languageName) }

    var addTitle: String {
        downloadMB > 0
            ? localized("foreign_add_size", String(downloadMB))
            : localized("foreign_add")
    }

    var downloadingTitle: String { localized("foreign_downloading", languageName) }
}

/// Written by the keyboard when the user answers a foreign-language offer.
struct ForeignAnswer: Codable, Equatable {
    enum Choice: String, Codable, Equatable {
        case accept, decline
    }

    let recordingID: UUID
    let code: String
    let choice: Choice
    var answeredAt = Date.now
}
