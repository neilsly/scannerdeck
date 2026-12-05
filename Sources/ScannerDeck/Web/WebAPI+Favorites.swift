import Foundation
import ScannerKit

/// Favorites, read-only.
extension WebAPI {
    func favoritesSystem(list: String, system: String) -> HTTPResponse {
        guard let l = UUID(uuidString: list), let s = UUID(uuidString: system), let sys = favorites.system(l, s) else {
            return Self.notFound("That favorites list or system no longer exists. Reload the favorites.")
        }
        return .json(FavSystemDetailDTO(sys))
    }
}
