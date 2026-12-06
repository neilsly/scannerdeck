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
    /// 1. the saved choice (`savedUID`) when that device is connected;
    /// 2. else the first device whose name contains `preferredNameFragment` (case-insensitive);
    /// 3. else the system default input when it's in the list;
    /// 4. else the first device; nil when there are none.
    ///
    /// A saved choice that isn't connected is skipped but not forgotten by the caller, so it
    /// is used again when the device comes back.
    public static func choose(_ devices: [Candidate], savedUID: String?, systemDefaultUID: String?,
                              preferredNameFragment: String = preferredNameFragment) -> String? {
        if let savedUID, !savedUID.isEmpty, devices.contains(where: { $0.uid == savedUID }) { return savedUID }
        if !preferredNameFragment.isEmpty,
           let line = devices.first(where: { $0.name.range(of: preferredNameFragment, options: .caseInsensitive) != nil }) {
            return line.uid
        }
        if let systemDefaultUID, devices.contains(where: { $0.uid == systemDefaultUID }) { return systemDefaultUID }
        return devices.first?.uid
    }
}
