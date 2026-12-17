import Foundation

/// The signed-in user's role on a Drive item.
public enum DriveRole: String, Hashable, Codable, Sendable {
    case owner
    case edit
    case view
}

public struct DriveItem: Hashable, Codable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var isFolder: Bool
    public var parentId: String?
    public var size: Int64?
    public var contentType: String?
    public var updatedAt: Date
    public var role: DriveRole

    public init(
        id: String, name: String, isFolder: Bool, parentId: String? = nil, size: Int64? = nil,
        contentType: String? = nil, updatedAt: Date, role: DriveRole
    ) {
        self.id = id
        self.name = name
        self.isFolder = isFolder
        self.parentId = parentId
        self.size = size
        self.contentType = contentType
        self.updatedAt = updatedAt
        self.role = role
    }
}
