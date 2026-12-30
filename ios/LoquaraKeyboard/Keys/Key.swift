import Foundation

enum Key: Hashable {
    /// In lower case; shift changes only what it types.
    case character(String)
    case space, enter, backspace, shift, globe
    /// Switches to another page of keys.
    case page(KeyPage)

    /// These follow a finger that slides over them and type when it leaves.
    var isTyped: Bool {
        switch self {
        case .character, .space, .enter: true
        case .backspace, .shift, .globe, .page: false
        }
    }
}

enum KeyPage: Hashable {
    case letters, numbers, symbols

    var rows: [[String]] {
        switch self {
        case .letters: ["qwertyuiop", "asdfghjkl", "zxcvbnm"].map { $0.map(String.init) }
        case .numbers: ["1234567890", "-/:;()$&@\"", ".,?!'"].map { $0.map(String.init) }
        case .symbols: ["[]{}#%^*+=", "_\\|~<>€£¥•", ".,?!'"].map { $0.map(String.init) }
        }
    }

    /// Where the key next to the third row leads. Letters have shift there.
    var neighbour: KeyPage? {
        switch self {
        case .letters: nil
        case .numbers: .symbols
        case .symbols: .numbers
        }
    }
}

/// What the keyboard has to know about the text field.
struct KeyField: Equatable {
    enum Capitals {
        case never, sentences, words, always
    }

    enum Purpose {
        case text, address, email
    }

    var page = KeyPage.letters
    var purpose = Purpose.text
    var capitals = Capitals.sentences

    /// Extra keys beside the space bar.
    var extras: [String] {
        switch purpose {
        case .text: []
        case .address: [".", "/"]
        case .email: ["@", "."]
        }
    }
}
