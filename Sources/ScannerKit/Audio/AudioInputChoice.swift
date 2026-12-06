import Foundation

/// Picks which audio input to capture from, by UID.
public enum AudioInputChoice {
    /// An input device as far as the choice is concerned.
    public struct Candidate: Equatable, Sendable {
        public var uid: String
        public var name: String

        public init(uid: String, name: String) {
            self.uid = uid
            self.name = name
        }
    }

    /// The name fragment that marks the scanner's line input by default
    /// (e.g. "CUBILUX HLMS-C4 Line IN").
    public static let preferredNameFragment = "Line"

    /// The device to use:
    /// 1. a saved choice (`savedUID`) when that device is connected, else nil: wait for it
    ///    to come back rather than switch to another input;
    /// 2. automatic (no saved choice): the first device whose name contains
    ///    `preferredNameFragment` (case-insensitive), else nil.
    ///
    /// It never falls back to the system default input on its own: that's usually the Mac's
    /// microphone, and room audio would be recorded as calls and streamed to web listeners.
    /// Any other device can be chosen explicitly in Settings.
    public static func choose(_ devices: [Candidate], savedUID: String?, systemDefaultUID: String? = nil,
                              preferredNameFragment: String = preferredNameFragment) -> String? {
        if let savedUID, !savedUID.isEmpty {
            return devices.contains(where: { $0.uid == savedUID }) ? savedUID : nil
        }
        guard !preferredNameFragment.isEmpty else { return nil }
        return devices.first(where: { $0.name.range(of: preferredNameFragment, options: .caseInsensitive) != nil })?.uid
    }
}
