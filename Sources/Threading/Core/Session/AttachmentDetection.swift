import Foundation

/// Stable preference keys shared by the desktop hosts. Detection is opt-out, while widening
/// the scanned-file scope is opt-in.
enum AttachmentDetectionPreferences {
    static let disabledAgentKindsKey = "disabledAttachmentDetectionAgentKinds"
    static let includesOutsideProjectKey = "includesAttachmentsOutsideProject"
}

/// The content policy shared by main agents, children, live streams and transcript replay.
/// Completed assistant prose and explicitly read images are references. Thinking, arbitrary
/// tool inputs/results and reads of other file types are not.
enum AttachmentDetection {
    static func assistantTexts(in event: StreamEvent) -> [String] {
        switch event {
        case .assistantMessage(let blocks):
            return blocks.compactMap { block in
                switch block {
                case .text(let text):
                    return text.isEmpty ? nil : text
                case .toolUse(_, .read, let input):
                    return imageReference(path: (input["file_path"] ?? input["path"]
                        ?? input["local_path"])?.stringValue)
                default:
                    return nil
                }
            }
        case .turnFinished(let text, _, _):
            return text.flatMap { $0.isEmpty ? nil : [$0] } ?? []
        default:
            return []
        }
    }

    /// Encode a literal path as one scanner token, preserving spaces, quotes and percent signs.
    /// Classification here is lexical; resolution and scope checks still happen on the worker.
    static func imageReference(path: String?) -> String? {
        guard let path, !path.isEmpty,
              path.utf8.prefix(maximumImagePathBytes + 1).count <= maximumImagePathBytes,
              !path.utf8.contains(0),
              AttachmentReferenceDetector.isImage(URL(fileURLWithPath: path))
        else { return nil }
        return path.addingPercentEncoding(withAllowedCharacters: imagePathCharacters)
    }

    private static let imagePathCharacters = CharacterSet.alphanumerics
        .union(CharacterSet(charactersIn: "/.-_~"))
    private static let maximumImagePathBytes = 4_096
}
