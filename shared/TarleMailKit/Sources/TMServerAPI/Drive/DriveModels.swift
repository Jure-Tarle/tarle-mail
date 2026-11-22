import Foundation
import TMModel

// Wire types of the B6 routes (docs/native-api-b6.md, `DriveItemDto` in src/lib/drive/types.d.ts).

/// An item of the Drive listing: a file, a folder, or an email attachment (`source` is set then and `id` is the
/// attachment id, which is read through ``DriveAPI/downloadAttachment(attachmentID:to:resumeETag:progress:)``).
public struct DriveEntry: Hashable, Codable, Sendable, Identifiable {
    public enum Kind: String, Hashable, Codable, Sendable {
        case file
        case folder
    }

    public struct Source: Hashable, Codable, Sendable {
        public enum Direction: String, Hashable, Codable, Sendable {
            case inbound
            case outbound
        }

        public var messageId: String
        public var subject: String
        public var direction: Direction
        public var canDelete: Bool
    }

    public var id: String
    public var kind: Kind
    public var name: String
    public var size: Int64
    public var contentType: String
    public var parentId: String?
    public var ownerId: String
    public var ownerName: String
    public var ownerHasAvatar: Bool
    public var role: DriveRole
    public var shared: Bool
    /// Only for the owner. Set while the public link is on.
    public var linkToken: String?
    public var trashedAt: Date?
    public var updatedAt: Date
    public var source: Source?
}

public struct DriveCrumb: Hashable, Codable, Sendable, Identifiable {
    public var id: String
    public var name: String
}

/// Answer of ``DriveAPI/list(view:parent:query:types:)``.
public struct DriveListing: Hashable, Codable, Sendable {
    public var items: [DriveEntry]
    /// Breadcrumb of the listed folder; empty for the views.
    public var path: [DriveCrumb]
    /// The user's role on the listed folder (`owner` for My Drive and Trash, `view` for Shared and Attachments).
    public var role: DriveRole
    public var storageUsed: Int64
    /// Nil without a quota.
    public var storageLimit: Int64?
}

public enum DriveView: String, Sendable {
    case my
    case shared
    case trash
    case attachments
}

/// The `types` filter. Folders stay in the list so the user can still browse into them.
public enum DriveCategory: String, Sendable {
    case photos
    case videos
    case documents
    case others
}

/// One of the user's own folders (flat, not trashed), for a move target picker.
public struct DriveFolder: Hashable, Codable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var parentId: String?
}

public enum DriveShareRole: String, Hashable, Codable, Sendable {
    case view
    case edit
}

public struct DriveShare: Hashable, Codable, Sendable, Identifiable {
    public var id: String
    public var userId: String
    public var name: String
    public var email: String
    public var role: DriveShareRole
}

/// Owner-only view of an item's sharing.
public struct DriveSharing: Hashable, Codable, Sendable {
    public var shares: [DriveShare]
    /// Nil while the public link is off.
    public var linkToken: String?
}

public enum DriveBulkAction: String, Sendable {
    case trash
    case restore
    case move
    /// Only removes items that are already in the trash.
    case delete
}

public enum DriveAttachmentAction: String, Sendable {
    case trash
    case restore
    /// Only removes attachments that are already trashed.
    case delete
}

/// Answer of ``DriveAPI/attachments(_:ids:)``: `denied` counts attachments the key or the mailbox permission excluded.
public struct DriveAttachmentResult: Hashable, Codable, Sendable {
    public var count: Int
    public var denied: Int
}

/// An open upload: send the parts that are not in `uploaded` (1-based part numbers).
public struct DriveUploadSession: Hashable, Sendable {
    public var id: String
    /// Every part but the last has exactly this many bytes.
    public var partSize: Int
    public var parts: Int
    public var uploaded: Set<Int>
    /// True when the server found an open upload with the same name, size, folder and fingerprint.
    public var resumed: Bool
}

public enum DriveUploadStart: Sendable {
    case open(DriveUploadSession)
    /// An empty file is stored at once.
    case complete(DriveEntry)
}

extension DriveUploadStart: Decodable {
    private enum Keys: String, CodingKey { case id, partSize, parts, uploaded, resumed, item, complete }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        if try container.decodeIfPresent(Bool.self, forKey: .complete) == true {
            self = .complete(try container.decode(DriveEntry.self, forKey: .item))
            return
        }
        self = .open(DriveUploadSession(
            id: try container.decode(String.self, forKey: .id),
            partSize: try container.decode(Int.self, forKey: .partSize),
            parts: try container.decode(Int.self, forKey: .parts),
            uploaded: Set(try container.decodeIfPresent([Int].self, forKey: .uploaded) ?? []),
            resumed: try container.decodeIfPresent(Bool.self, forKey: .resumed) ?? false
        ))
    }
}

/// Where a download stands. Keep `etag` to resume the file later.
public struct DriveDownloadProgress: Hashable, Sendable {
    public var receivedBytes: Int64
    public var totalBytes: Int64
    /// The ETag of the file version being written; nil if the server sent none.
    public var etag: String?
}

public struct DriveDownloadResult: Hashable, Sendable {
    public var bytes: Int64
    public var etag: String?
    /// Bytes that were already in the file when the call started and were kept.
    public var resumedFrom: Int64
}

public enum DriveTransferError: Error, Equatable, Sendable {
    /// The file on the server changed while it was downloaded, twice in a row.
    case fileChanged
    /// The answer to a ranged request did not fit the request.
    case badRange(String)
    case unreadableFile(String)
}
