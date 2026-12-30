import Foundation

/// Where dictated text may appear by itself. Everywhere else the user has to ask for it, as it may be private.
struct TextTarget: Codable, Equatable {
    /// One appearance of a keyboard: the user tapped Done there.
    var keyboard: UUID?
    /// The field in which the user started dictating.
    var document: UUID?

    func matches(_ place: TextTarget) -> Bool {
        (keyboard != nil && keyboard == place.keyboard) || (document != nil && document == place.document)
    }
}
