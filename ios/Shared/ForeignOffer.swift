import Foundation

/// A question about a language that was spoken but not chosen yet, shown on one surface at a time.
struct ForeignOffer: Codable, Equatable {
    enum Step: String, Codable, Equatable {
        case asking, downloading, offline, reading, done, failed
    }

    enum Surface: String, Codable, Equatable {
        case app, keyboard, liveActivity
    }

    let recordingID: UUID
    /// Existing note replaced after re-transcription, or nil when nothing was recognized.
    var noteID: Int64?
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
    /// The keyboard wanted the text, so it offers to replace it there.
    var fromKeyboard = false
    /// The note before the correction, to tell whether it was edited and to undo.
    var previousText = ""
    var previousLanguage = ""
    /// A note the correction made, as the old one was edited or there was none.
    var createdNoteID: Int64?
    var isNewNote = false
    /// Accepting chose the language, so cancelling takes it back.
    var addedLanguage = false
    var acceptedAt: Date?
    var isMobileData = false

    /// The user said yes and the work is not done yet.
    var isAccepted: Bool { step != .asking && step != .done }

    var questionTitle: String { localized("foreign_question", languageName) }
    /// For the keyboard strip, where there is room for a word or two.
    var shortQuestion: String {
        let text = localized("foreign_question_short", languageName)
        return text.prefix(1).uppercased() + text.dropFirst()
    }
    var sizeText: String? { downloadMB > 0 ? localized("foreign_size", String(downloadMB)) : nil }
    var questionBody: String {
        let body =
            downloadMB > 0
            ? localized("foreign_download_body", String(downloadMB)) : localized("foreign_correct_body")
        return isMobileData ? "\(body) \(localized("foreign_mobile_data"))" : body
    }
    var addedText: String { localized("foreign_added", languageName) }
    var doneTitle: String { localized(isNewNote ? "foreign_done_new" : "foreign_done") }
    var percentText: String { localized("foreign_percent", String(percent)) }

    /// What the card says now, in one or two lines.
    var title: String {
        switch step {
        case .asking: questionTitle
        case .downloading: localized("foreign_downloading", languageName)
        case .offline: localized("foreign_offline")
        case .reading: localized("foreign_reading")
        case .done: doneTitle
        case .failed: failure ?? localized("error_download")
        }
    }

    var detail: String? {
        switch step {
        case .asking: questionBody
        case .downloading: percentText
        case .offline: localized("foreign_offline_body")
        case .reading, .done: addedText
        case .failed: nil
        }
    }
}

/// Written by the keyboard when the user answers a foreign-language offer.
struct ForeignAnswer: Codable, Equatable {
    enum Choice: String, Codable, Equatable {
        /// `end` closes the question or the result without counting as a no.
        case accept, decline, end
    }

    let recordingID: UUID
    let code: String
    let choice: Choice
    var answeredAt = Date.now
}
