import Foundation

public struct ProfileLibraryEntry: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let displayName: String
    public let updatedAt: Date
    public let recordedPromptCount: Int
    public let setupCompleted: Bool

    public init(profile: VoiceProfile) {
        id = profile.id
        displayName = profile.displayName
        updatedAt = profile.updatedAt
        recordedPromptCount = profile.recordings.count
        setupCompleted = profile.setupCompleted
    }
}

public final class ProfileLibraryStore {
    private let rootDirectory: URL
    private let profilesDirectory: URL
    private let activeProfileFileURL: URL
    private let fileManager: FileManager

    public init(rootDirectory: URL, fileManager: FileManager = .default) {
        self.rootDirectory = rootDirectory
        self.profilesDirectory = rootDirectory.appendingPathComponent("profiles", isDirectory: true)
        self.activeProfileFileURL = rootDirectory.appendingPathComponent("active-profile", isDirectory: false)
        self.fileManager = fileManager
    }

    public func loadOrCreateActiveProfile() throws -> (profile: VoiceProfile, profileStore: ProfileStore, profiles: [ProfileLibraryEntry]) {
        try ensureProfilesDirectory()
        try migrateLegacyProfileIfNeeded()

        var profiles = try loadProfiles()
        if profiles.isEmpty {
            let created = try createProfile(named: "My Personal Voice")
            return created
        }

        let requestedID = try loadActiveProfileID()
        let selected = profiles.first(where: { $0.id == requestedID }) ?? profiles[0]
        try saveActiveProfileID(selected.id)
        let store = makeProfileStore(id: selected.id)
        guard let profile = try store.loadProfile() else {
            throw StudioError.persistenceFailed(reason: "The selected voice profile is missing its profile data.")
        }
        profiles = try loadProfiles()
        return (profile, store, profiles)
    }

    public func createProfile(named name: String) throws -> (profile: VoiceProfile, profileStore: ProfileStore, profiles: [ProfileLibraryEntry]) {
        let cleanedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedName.isEmpty else {
            throw StudioError.emptyInputText
        }

        try ensureProfilesDirectory()
        let profile = VoiceProfile(displayName: cleanedName)
        let store = makeProfileStore(id: profile.id)
        try store.saveProfile(profile)
        try saveActiveProfileID(profile.id)
        return (profile, store, try loadProfiles())
    }

    public func activateProfile(id: UUID) throws -> (profile: VoiceProfile, profileStore: ProfileStore, profiles: [ProfileLibraryEntry]) {
        let profiles = try loadProfiles()
        guard profiles.contains(where: { $0.id == id }) else {
            throw StudioError.persistenceFailed(reason: "The selected voice profile could not be found.")
        }

        let store = makeProfileStore(id: id)
        guard let profile = try store.loadProfile() else {
            throw StudioError.persistenceFailed(reason: "The selected voice profile is missing its profile data.")
        }
        try saveActiveProfileID(id)
        return (profile, store, profiles)
    }

    public func loadProfiles() throws -> [ProfileLibraryEntry] {
        guard fileManager.fileExists(atPath: profilesDirectory.path) else { return [] }

        do {
            let directories = try fileManager.contentsOfDirectory(
                at: profilesDirectory,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )
            return try directories
                .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
                .compactMap { directory in
                    guard let profile = try ProfileStore(
                        paths: LocalStoragePaths(rootDirectory: directory),
                        fileManager: fileManager
                    ).loadProfile() else {
                        return nil
                    }
                    return ProfileLibraryEntry(profile: profile)
                }
                .sorted {
                    if $0.updatedAt == $1.updatedAt {
                        return $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
                    }
                    return $0.updatedAt > $1.updatedAt
                }
        } catch let error as StudioError {
            throw error
        } catch {
            throw StudioError.persistenceFailed(reason: error.localizedDescription)
        }
    }

    private func makeProfileStore(id: UUID) -> ProfileStore {
        ProfileStore(
            paths: LocalStoragePaths(rootDirectory: profilesDirectory.appendingPathComponent(id.uuidString, isDirectory: true)),
            fileManager: fileManager
        )
    }

    private func ensureProfilesDirectory() throws {
        do {
            try fileManager.createDirectory(at: profilesDirectory, withIntermediateDirectories: true)
        } catch {
            throw StudioError.persistenceFailed(reason: error.localizedDescription)
        }
    }

    private func migrateLegacyProfileIfNeeded() throws {
        let legacyPaths = LocalStoragePaths(rootDirectory: rootDirectory)
        guard fileManager.fileExists(atPath: legacyPaths.profileFileURL.path),
              let legacyProfile = try ProfileStore(paths: legacyPaths, fileManager: fileManager).loadProfile() else {
            return
        }

        let destination = profilesDirectory.appendingPathComponent(legacyProfile.id.uuidString, isDirectory: true)
        do {
            try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
            let items = [
                legacyPaths.profileFileURL,
                legacyPaths.promptRecordingsDirectory,
                legacyPaths.correctionsDirectory,
                legacyPaths.generatedAudioDirectory,
                legacyPaths.importedModelDirectory.deletingLastPathComponent()
            ]
            for item in items where fileManager.fileExists(atPath: item.path) {
                let target = destination.appendingPathComponent(item.lastPathComponent, isDirectory: item.hasDirectoryPath)
                if !fileManager.fileExists(atPath: target.path) {
                    try fileManager.moveItem(at: item, to: target)
                }
            }
            try saveActiveProfileID(legacyProfile.id)
        } catch let error as StudioError {
            throw error
        } catch {
            throw StudioError.persistenceFailed(reason: error.localizedDescription)
        }
    }

    private func loadActiveProfileID() throws -> UUID? {
        guard fileManager.fileExists(atPath: activeProfileFileURL.path) else { return nil }
        do {
            let value = try String(contentsOf: activeProfileFileURL, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return UUID(uuidString: value)
        } catch {
            throw StudioError.persistenceFailed(reason: error.localizedDescription)
        }
    }

    private func saveActiveProfileID(_ id: UUID) throws {
        do {
            try Data(id.uuidString.utf8).write(to: activeProfileFileURL, options: [.atomic])
        } catch {
            throw StudioError.persistenceFailed(reason: error.localizedDescription)
        }
    }
}
