import SillageCore

// The macOS SDK also imports a C struct named `TextRange` from AppleEvents
// through AppKit, which makes a bare `TextRange` ambiguous in this target.
// A module-local declaration takes precedence over imported candidates.
typealias TextRange = SillageCore.TextRange
