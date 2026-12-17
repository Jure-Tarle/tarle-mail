public enum UserRole: String, Hashable, Codable, Sendable {
    case user
    case admin
}

public struct AdminAccount: Hashable, Codable, Sendable, Identifiable {
    public var id: String
    public var email: String
    public var displayName: String?
    public var role: UserRole
    public var isPrimaryAdmin: Bool
    public var canManageUsers: Bool
    public var canManageDomains: Bool
    public var isDisabled: Bool

    public init(
        id: String, email: String, displayName: String? = nil, role: UserRole, isPrimaryAdmin: Bool = false,
        canManageUsers: Bool = false, canManageDomains: Bool = false, isDisabled: Bool = false
    ) {
        self.id = id
        self.email = email
        self.displayName = displayName
        self.role = role
        self.isPrimaryAdmin = isPrimaryAdmin
        self.canManageUsers = canManageUsers
        self.canManageDomains = canManageDomains
        self.isDisabled = isDisabled
    }
}

public struct Domain: Hashable, Codable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var isVerified: Bool

    public init(id: String, name: String, isVerified: Bool) {
        self.id = id
        self.name = name
        self.isVerified = isVerified
    }
}
