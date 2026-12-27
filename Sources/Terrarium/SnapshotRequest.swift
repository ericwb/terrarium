import Foundation

/// `terrarium snapshot` asking the Terrarium process that runs a machine to do the
/// work. Both ways travel as JSON in a distributed notification's object.
struct SnapshotRequest: Codable, Equatable {
    static let notification = Notification.Name("local.terrarium.snapshot")

    enum Action: String, Codable { case take, goBack }
    var id = UUID().uuidString
    var machine: String       // machine id
    var action: Action
    var name: String?         // take: the new snapshot's name
    var snapshot: String?     // goBack: the snapshot's id
    var savingCurrent = true  // goBack: take one of the present first

    /// The first reply says the work has begun; the second how it ended.
    struct Reply: Codable, Equatable {
        static let notification = Notification.Name("local.terrarium.snapshot.reply")
        var request: String
        var finished: Bool
        var error: String?
    }
}

extension Encodable {
    func post(as name: Notification.Name) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        DistributedNotificationCenter.default().postNotificationName(
            name, object: String(decoding: data, as: UTF8.self), userInfo: nil, deliverImmediately: true)
    }
}

extension Decodable {
    static func from(_ n: Notification) -> Self? {
        (n.object as? String).flatMap { try? JSONDecoder().decode(Self.self, from: Data($0.utf8)) }
    }
}
