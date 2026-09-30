import Foundation
import CryptoKit

/// BitTorrent (v1) hashes each piece with SHA-1 — used here for verifying
/// local files against a .torrent's piece hashes, not for anything
/// security-sensitive, so Insecure.SHA1 is the right (and only) fit.
enum SHA1 {
    static func digest(of data: Data) -> Data {
        Data(Insecure.SHA1.hash(data: data))
    }
}
