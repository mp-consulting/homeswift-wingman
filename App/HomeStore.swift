import HomeKit
import UIKit

/// The homes HomeKit gives this app, kept current through HomeKit's delegates.
///
/// Every accessory gets this store as its delegate and notifications on the characteristics that send events, so
/// `events` shows whether HomeKit keeps pushing changes while the app sits in the menu bar.
@MainActor
final class HomeStore: NSObject, WingmanStore {
    var homeIdentifiers: [String] { homes.map(\.uniqueIdentifier.uuidString) }
    struct Event {
        /// Counts from 1 for the app's life: `GET /events?since=` answers the newer ones.
        let seq: Int
        let time: Date
        let home: String
        /// "value" for a characteristic's new value; "homes" when what `GET /homes` answers changed (accessories,
        /// rooms, zones, service groups, names, reachability), for bridges to read the homes again; "scenes" or "automations" when those
        /// changed; "settings" when the owner changed what `GET /info` reports. Only a "value" event names a
        /// characteristic.
        let kind: String
        let accessory: String
        let accessoryID: String?
        let characteristic: String?
        let characteristicID: String?
        let type: String?
        let value: Any?
        let appState: String
    }

    var onChange: (() -> Void)?
    /// Called after each event, for the server's waiting `GET /events`.
    var onEvent: (() -> Void)?
    private(set) var lastSeq = 0
    /// The oldest event kept (500 at most): a client asking `since` an earlier one missed some.
    var firstSeq: Int { events.first?.seq ?? lastSeq + 1 }
    private var manager: HMHomeManager?
    private var readiness = HomesReadiness()
    var homesLoaded: Bool { readiness.isLoaded }
    private(set) var events: [Event] = []
    private(set) var eventCount = 0
    /// For a soak test: when the app started, and how many events arrived in each hour since.
    private let startedAt = Date()
    private(set) var lastEventAt: Date?
    private var eventsPerHour: [String: Int] = [:]
    private(set) var lastRefresh: [String: Any]?
    private var notificationErrors: [String: Int] = [:]
    private var lastValueChange: [UUID: Date] = [:]
    private var identityReads: Set<UUID> = []
    private var identityReadAttempts: [UUID: Date] = [:]
    /// HomeKit reports one edit in Home as several delegate calls: they make one event of each kind and home a second
    /// later. Keyed by kind and home id, so two homes changing in the same second make two events.
    private var pendingStructureChanges: [String: (home: String, accessory: String)] = [:]

    var homes: [HMHome] { manager?.homes ?? [] }

    func start() {
        let manager = HMHomeManager()
        manager.delegate = self
        self.manager = manager
    }

    var authorization: String {
        guard let status = manager?.authorizationStatus else { return "unknown" }
        if status.contains(.authorized) { return "authorized" }
        if status.contains(.restricted) { return "restricted" }
        if status.contains(.determined) { return "denied" }
        return "not determined"
    }

    var notReady: String? {
        guard authorization == "authorized" else { return "Wingman has no access to Home data (\(authorization)): allow it in System Settings › Privacy & Security › HomeKit" }
        return homesLoaded ? nil : "Apple Home is still loading: try again in a moment"
    }

    var accessoryCount: Int { homes.reduce(0) { $0 + $1.accessories.count } }

    var summary: String {
        guard authorization == "authorized" else { return "HomeKit: \(authorization)" }
        guard homesLoaded else { return "Loading homes…" }
        let rooms = homes.reduce(0) { $0 + $1.rooms.count }
        let unreachable = homes.reduce(0) { $0 + $1.accessories.filter { !$0.isReachable }.count }
        var text = "\(homes.count) home\(homes.count == 1 ? "" : "s"), \(rooms) rooms, \(accessoryCount) accessories"
        if unreachable > 0 { text += " (\(unreachable) not responding)" }
        return text
    }

    // MARK: Watching

    private func watchAll() {
        for home in homes {
            home.delegate = self
            for accessory in home.accessories { watch(accessory) }
        }
    }

    private func watch(_ accessory: HMAccessory) {
        accessory.delegate = self
        readMissingIdentity(of: accessory)
        for service in accessory.services {
            for characteristic in service.characteristics
            where characteristic.properties.contains(HMCharacteristicPropertySupportsEventNotification) && !characteristic.isNotificationEnabled {
                characteristic.enableNotification(true) { [weak self] error in
                    guard let error else { return }
                    MainActor.assumeIsolated { self?.notificationErrors[Self.describe(error), default: 0] += 1 }
                }
            }
        }
    }

    /// HomeKit may load the Serial Number characteristic without its value. It does not send notifications for
    /// Accessory Information, so bridges otherwise mistake a present accessory for one absent from the Home.
    private func readMissingIdentity(of accessory: HMAccessory) {
        for characteristic in accessory.services.filter({ $0.serviceType == HMServiceTypeAccessoryInformation }).flatMap(\.characteristics)
        where characteristic.characteristicType == HMCharacteristicTypeSerialNumber
            && characteristic.properties.contains(HMCharacteristicPropertyReadable) {
            if let serial = characteristic.value as? String, !serial.isEmpty { continue }
            let id = characteristic.uniqueIdentifier
            guard !identityReads.contains(id), Date().timeIntervalSince(identityReadAttempts[id] ?? .distantPast) >= 30 else { continue }
            identityReads.insert(id)
            identityReadAttempts[id] = Date()
            characteristic.readValue { [weak self] error in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.identityReads.remove(id)
                    guard error == nil, let serial = characteristic.value as? String, !serial.isEmpty else { return }
                    self.structureChanged("homes", self.home(of: accessory), accessory)
                }
            }
        }
    }

    private func record(_ characteristic: HMCharacteristic, of accessory: HMAccessory) {
        eventCount += 1
        lastValueChange[characteristic.uniqueIdentifier] = Date()
        lastEventAt = Date()
        eventsPerHour[String(ISO8601DateFormatter().string(from: Date()).prefix(13)), default: 0] += 1
        lastSeq += 1
        let event = Event(
            seq: lastSeq, time: Date(), home: home(of: accessory)?.name ?? "", kind: "value", accessory: accessory.name,
            accessoryID: accessory.uniqueIdentifier.uuidString, characteristic: characteristic.localizedDescription,
            characteristicID: characteristic.uniqueIdentifier.uuidString, type: characteristic.characteristicType,
            value: characteristic.value, appState: Self.appState
        )
        append(event)
    }

    /// Notes a change to the homes' structure: `kind` is "homes" (what `GET /homes` answers), "scenes" or
    /// "automations". Value statistics (`eventCount`, `eventsPerHour`) leave it out.
    func structureChanged(_ kind: String, _ home: HMHome?, _ accessory: HMAccessory? = nil) {
        onChange?()
        let key = "\(kind) \(home?.uniqueIdentifier.uuidString ?? "")"
        guard pendingStructureChanges[key] == nil else { return }
        pendingStructureChanges[key] = (home?.name ?? "", accessory?.name ?? "")
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, let pending = self.pendingStructureChanges.removeValue(forKey: key) else { return }
            self.appendStructureEvent(kind, home: pending.home, accessory: pending.accessory)
        }
    }

    func settingsChanged() { appendStructureEvent("settings", home: "", accessory: "") }

    private func appendStructureEvent(_ kind: String, home: String, accessory: String) {
        lastSeq += 1
        append(Event(
            seq: lastSeq, time: Date(), home: home, kind: kind, accessory: accessory,
            accessoryID: nil, characteristic: nil, characteristicID: nil, type: nil, value: nil, appState: Self.appState
        ))
    }

    private func append(_ event: Event) {
        events.append(event)
        if events.count > 500 { events.removeFirst(events.count - 500) }
        onChange?()
        onEvent?()
    }

    private func home(of accessory: HMAccessory) -> HMHome? {
        homes.first { $0.accessories.contains(accessory) }
    }

    // MARK: Reading every value

    /// Reads every readable characteristic, to see what HomeKit answers (and refuses) from a menu bar app.
    func readAll() async -> [String: Any] {
        let characteristics = homes.flatMap(\.accessories).flatMap(\.services).flatMap(\.characteristics)
            .filter { $0.properties.contains(HMCharacteristicPropertyReadable) }
        let started = Date()
        let state = Self.appState
        var failures: [String: Int] = [:]
        var failedBy: [String: Int] = [:]
        var succeeded = 0
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            var pending = characteristics.count
            guard pending > 0 else { continuation.resume(); return }
            for characteristic in characteristics {
                characteristic.readValue { error in
                    MainActor.assumeIsolated {
                        if let error {
                            failures[Self.describe(error), default: 0] += 1
                            let accessory = characteristic.service?.accessory
                            let key = "\(accessory?.manufacturer ?? "?") · \(accessory?.name ?? "?") · \(characteristic.localizedDescription)"
                            failedBy[key, default: 0] += 1
                        } else {
                            succeeded += 1
                        }
                        pending -= 1
                        if pending == 0 { continuation.resume() }
                    }
                }
            }
        }
        let result: [String: Any] = [
            "characteristics": characteristics.count,
            "succeeded": succeeded,
            "failures": failures,
            "failed": failedBy,
            "seconds": (Date().timeIntervalSince(started) * 100).rounded() / 100,
            "appState": state,
            "finishedAt": ISO8601DateFormatter().string(from: Date()),
        ]
        lastRefresh = result
        // Explicit reads can recover identities too; bridges need a fresh inventory, not just refreshed panel data.
        structureChanged("homes", nil)
        return result
    }

    // MARK: Writing a value

    /// Locks, garage doors and alarms: written only while `Settings.allowSecurity` is on.
    static let securityTypes: Set<String> = [
        HMCharacteristicTypeTargetLockMechanismState, HMCharacteristicTypeTargetDoorState,
        HMCharacteristicTypeTargetSecuritySystemState,
    ]

    /// Writes `value` to the characteristic with id `type` (its `id` in `/homes`), else to the first writable
    /// characteristic of `type` (a HAP UUID or HomeKit's description, such as "Power State") on the accessory with id
    /// or exact name `accessory`.
    func write(accessory: String, characteristic type: String, value: Any, allowSecurity: Bool) async -> [String: Any] {
        guard let target = homes.flatMap(\.accessories).first(where: { $0.uniqueIdentifier.uuidString == accessory || $0.name == accessory })
        else { return ["error": "no accessory \(accessory)"] }
        // The native HomeKit action also works when Identify is absent from the service list.
        if type == "Identify" {
            guard target.supportsIdentify else { return ["error": "this accessory does not support Identify"] }
            guard let enabled = value as? Bool, enabled else { return ["error": "Identify requires true"] }
            let error: Error? = await withCheckedContinuation { continuation in
                target.identify { error in continuation.resume(returning: error) }
            }
            if let error { return ["error": Self.describe(error)] }
            return ["accessory": target.name, "characteristic": "Identify", "written": true]
        }
        let found = Self.writableCharacteristic(of: target, named: type)
        guard let characteristic = found.match else { return ["error": found.problem ?? "no characteristic \(type)"] }
        if !allowSecurity, Self.securityTypes.contains(characteristic.characteristicType) {
            return ["error": "\(characteristic.localizedDescription) is a security control; turn on Let bridges operate locks and doors in Wingman's settings",
                    "setting": "allowSecurity"]
        }
        let started = Date()
        let error: Error? = await withCheckedContinuation { continuation in
            characteristic.writeValue(value) { error in continuation.resume(returning: error) }
        }
        var result: [String: Any] = [
            "accessory": target.name,
            "characteristic": characteristic.localizedDescription,
            "seconds": (Date().timeIntervalSince(started) * 100).rounded() / 100,
            "appState": Self.appState,
        ]
        if let error { result["error"] = Self.describe(error) } else { result["written"] = Self.jsonValue(value) }
        if let current = characteristic.value { result["value"] = Self.jsonValue(current) }
        return result
    }

    static func writableCharacteristic(of accessory: HMAccessory, named name: String) -> (match: HMCharacteristic?, problem: String?) {
        CharacteristicLookup.writable(
            accessory.services.flatMap(\.characteristics), named: name, id: \.uniqueIdentifier.uuidString, type: \.characteristicType,
            description: \.localizedDescription, isWritable: { $0.properties.contains(HMCharacteristicPropertyWritable) })
    }

    // MARK: JSON

    func statusJSON() -> [String: Any] {
        var status: [String: Any] = [
            "authorization": authorization,
            "homesLoaded": homesLoaded,
            "homes": homes.count,
            "accessories": accessoryCount,
            "events": eventCount,
            "appState": Self.appState,
            "notificationErrors": notificationErrors,
            "startedAt": ISO8601DateFormatter().string(from: startedAt),
            "eventsPerHour": eventsPerHour,
        ]
        if let lastRefresh { status["lastRead"] = lastRefresh }
        if let lastEventAt { status["lastEventAt"] = ISO8601DateFormatter().string(from: lastEventAt) }
        return status
    }

    func homesJSON() -> [[String: Any]] {
        // Retry failed identity reads on the next inventory request, with a per-characteristic cooldown.
        for accessory in homes.flatMap(\.accessories) { readMissingIdentity(of: accessory) }
        return homes.map { home in
            // Each HomeKit property read copies: read once here.
            let defaultRoom = home.roomForEntireHome()
            let rooms = home.rooms
            let roomNames = Dictionary(uniqueKeysWithValues: (rooms + [defaultRoom]).map { ($0.uniqueIdentifier, $0.name) })
            let roomIDs = Set(rooms.map(\.uniqueIdentifier))
            return [
                "id": home.uniqueIdentifier.uuidString,
                "name": home.name,
                "primary": home.isPrimary,
                // HomeKit refuses structural edits from a user who does not administer the home.
                "editable": isAdministrator(home),
                "rooms": rooms.map { room in
                    ["id": room.uniqueIdentifier.uuidString, "name": room.name, "accessories": room.accessories.count] as [String: Any]
                },
                // Where accessories in no room are: never one of `rooms`, and an accessory's `roomID` there is null.
                "defaultRoom": ["id": defaultRoom.uniqueIdentifier.uuidString, "name": defaultRoom.name],
                "zones": home.zones.map { zone in
                    let zoneRooms = zone.rooms
                    return [
                        "id": zone.uniqueIdentifier.uuidString, "name": zone.name, "rooms": zoneRooms.map(\.name),
                        "roomIDs": zoneRooms.map(\.uniqueIdentifier.uuidString),
                    ] as [String: Any]
                },
                "serviceGroups": home.serviceGroups.map { group in
                    [
                        "id": group.uniqueIdentifier.uuidString, "name": group.name,
                        "services": group.services.map(\.uniqueIdentifier.uuidString),
                    ] as [String: Any]
                },
                "scenes": home.actionSets.map { set in
                    ["name": set.name, "type": set.actionSetType, "actions": set.actions.count] as [String: Any]
                },
                "accessories": home.accessories.map { accessory in
                    // HomeKit gives an accessory in no room the Default Room: recognised as the one not in `rooms`.
                    let room = accessory.room
                    let roomID: Any = room.flatMap { roomIDs.contains($0.uniqueIdentifier) ? $0.uniqueIdentifier.uuidString : nil } ?? NSNull()
                    var json = accessoryJSON(accessory, room: room.flatMap { roomNames[$0.uniqueIdentifier] })
                    json["roomID"] = roomID
                    return json
                },
            ]
        }
    }

    private func accessoryJSON(_ accessory: HMAccessory, room: String?) -> [String: Any] {
        // The bridge it sits behind, so a Homeswift bridge can leave out its own accessories.
        let bridge = accessory.isBridged ? homes.flatMap(\.accessories).first {
            $0.uniqueIdentifiersForBridgedAccessories?.contains(accessory.uniqueIdentifier) == true
        } : nil
        var json: [String: Any] = [
            "id": accessory.uniqueIdentifier.uuidString,
            "name": accessory.name,
            "category": accessory.category.localizedDescription,
            "reachable": accessory.isReachable,
            "supportsIdentify": accessory.supportsIdentify,
            "bridged": accessory.isBridged,
            "blocked": accessory.isBlocked,
        ]
        if let room { json["room"] = room }
        if let bridge {
            var info: [String: Any] = ["id": bridge.uniqueIdentifier.uuidString, "name": bridge.name]
            if let manufacturer = bridge.manufacturer { info["manufacturer"] = manufacturer }
            if let model = bridge.model { info["model"] = model }
            json["bridge"] = info
        }
        if let manufacturer = accessory.manufacturer { json["manufacturer"] = manufacturer }
        if let model = accessory.model { json["model"] = model }
        if let firmware = accessory.firmwareVersion { json["firmware"] = firmware }
        // Set for every accessory in the home, HAP ones too: Apple's fabric numbers them all.
        if let node = accessory.matterNodeID { json["matterNodeID"] = node }
        // Set only for a service of a Matter device (HMService.h).
        if accessory.services.contains(where: { $0.matterEndpointID != nil }) { json["matter"] = true }
        json["services"] = accessory.services.map { service in
            [
                "id": service.uniqueIdentifier.uuidString,
                "name": service.name,
                "type": service.serviceType,
                "description": service.localizedDescription,
                "primary": service.isPrimaryService,
                "characteristics": service.characteristics.map(characteristicJSON),
            ] as [String: Any]
        }
        return json
    }

    private func characteristicJSON(_ characteristic: HMCharacteristic) -> [String: Any] {
        var json: [String: Any] = [
            "id": characteristic.uniqueIdentifier.uuidString,
            "type": characteristic.characteristicType,
            "description": characteristic.localizedDescription,
            "properties": characteristic.properties.map(Self.shortProperty),
            "notifying": characteristic.isNotificationEnabled,
        ]
        if let value = characteristic.value { json["value"] = Self.jsonValue(value) }
        if let metadata = characteristic.metadata {
            if let format = metadata.format { json["format"] = format }
            if let units = metadata.units { json["units"] = units }
            if let minimum = metadata.minimumValue { json["min"] = minimum }
            if let maximum = metadata.maximumValue { json["max"] = maximum }
            if let step = metadata.stepValue { json["step"] = step }
            if let valid = metadata.validValues, !valid.isEmpty { json["validValues"] = valid }
            if let length = metadata.maxLength { json["maxLength"] = length }
        }
        if let changed = lastValueChange[characteristic.uniqueIdentifier] {
            json["changedAt"] = ISO8601DateFormatter().string(from: changed)
        }
        return json
    }

    /// The latest value changes, newest first; with `since`, only those after that `seq`, oldest first.
    func eventsJSON(since: Int? = nil) -> [[String: Any]] {
        let formatter = ISO8601DateFormatter()
        let chosen = since.map { since in events.filter { $0.seq > since } } ?? events.reversed()
        return chosen.map { event in
            var json: [String: Any] = [
                "seq": event.seq,
                "time": formatter.string(from: event.time),
                "home": event.home,
                "kind": event.kind,
                "accessory": event.accessory,
                "appState": event.appState,
            ]
            if let id = event.accessoryID { json["accessoryID"] = id }
            if let characteristic = event.characteristic { json["characteristic"] = characteristic }
            if let id = event.characteristicID { json["characteristicID"] = id }
            if let type = event.type { json["type"] = type }
            if let value = event.value { json["value"] = Self.jsonValue(value) }
            return json
        }
    }

    // MARK: Helpers

    static var appState: String {
        switch UIApplication.shared.applicationState {
        case .active: "active"
        case .inactive: "inactive"
        case .background: "background"
        @unknown default: "unknown"
        }
    }

    static func describe(_ error: Error) -> String {
        let error = error as NSError
        return "\(error.domain) \(error.code): \(error.localizedDescription)"
    }

    private static func shortProperty(_ property: String) -> String {
        switch property {
        case HMCharacteristicPropertyReadable: "read"
        case HMCharacteristicPropertyWritable: "write"
        case HMCharacteristicPropertySupportsEventNotification: "events"
        case HMCharacteristicPropertyHidden: "hidden"
        default: property
        }
    }

    static func jsonValue(_ value: Any) -> Any {
        switch value {
        case let data as Data: data.base64EncodedString()
        case let array as [Any]: array.map(jsonValue)
        case let dictionary as [String: Any]: dictionary.mapValues(jsonValue)
        case is NSNumber, is String: value
        default: String(describing: value)
        }
    }
}

extension HomeStore: @preconcurrency HMHomeManagerDelegate {
    func homeManagerDidUpdateHomes(_ manager: HMHomeManager) {
        // A manager replaced meanwhile has nothing to say.
        guard manager === self.manager else { return }
        homesChanged(confirm: readiness.reported(authorized: authorization == "authorized", isEmpty: homes.isEmpty))
    }

    func homeManager(_ manager: HMHomeManager, didUpdate status: HMHomeManagerAuthorizationStatus) {
        guard manager === self.manager else { return }
        homesChanged(confirm: readiness.accessChanged(authorized: authorization == "authorized", isEmpty: homes.isEmpty))
    }

    /// `confirm`: a new manager reports the homes again.
    private func homesChanged(confirm: Bool) {
        if confirm { start() }
        watchAll()
        // Bridges that asked before were refused, or read other homes.
        structureChanged("homes", nil)
    }

    func homeManager(_ manager: HMHomeManager, didAdd home: HMHome) {
        guard manager === self.manager else { return }
        homesChanged(confirm: readiness.reported(authorized: authorization == "authorized", isEmpty: homes.isEmpty))
    }

    func homeManager(_ manager: HMHomeManager, didRemove home: HMHome) {
        structureChanged("homes", home)
    }
}

extension HomeStore: @preconcurrency HMHomeDelegate {
    func home(_ home: HMHome, didAdd accessory: HMAccessory) {
        watch(accessory)
        structureChanged("homes", home, accessory)
    }

    func home(_ home: HMHome, didRemove accessory: HMAccessory) { structureChanged("homes", home, accessory) }
    func home(_ home: HMHome, didUpdate room: HMRoom, for accessory: HMAccessory) { structureChanged("homes", home, accessory) }
    func home(_ home: HMHome, didAdd room: HMRoom) { structureChanged("homes", home) }
    func home(_ home: HMHome, didRemove room: HMRoom) { structureChanged("homes", home) }
    func home(_ home: HMHome, didUpdateNameFor room: HMRoom) { structureChanged("homes", home) }
    func homeDidUpdateName(_ home: HMHome) { structureChanged("homes", home) }
    /// Becoming or ceasing to be an administrator changes `editable`.
    func homeDidUpdateAccessControl(forCurrentUser home: HMHome) { structureChanged("homes", home) }

    // Zones and service groups are in `/homes` too.
    func home(_ home: HMHome, didAdd zone: HMZone) { structureChanged("homes", home) }
    func home(_ home: HMHome, didRemove zone: HMZone) { structureChanged("homes", home) }
    func home(_ home: HMHome, didUpdateNameFor zone: HMZone) { structureChanged("homes", home) }
    func home(_ home: HMHome, didAdd room: HMRoom, to zone: HMZone) { structureChanged("homes", home) }
    func home(_ home: HMHome, didRemove room: HMRoom, from zone: HMZone) { structureChanged("homes", home) }
    func home(_ home: HMHome, didAdd group: HMServiceGroup) { structureChanged("homes", home) }
    func home(_ home: HMHome, didRemove group: HMServiceGroup) { structureChanged("homes", home) }
    func home(_ home: HMHome, didUpdateNameFor group: HMServiceGroup) { structureChanged("homes", home) }
    func home(_ home: HMHome, didAdd service: HMService, to group: HMServiceGroup) { structureChanged("homes", home) }
    func home(_ home: HMHome, didRemove service: HMService, from group: HMServiceGroup) { structureChanged("homes", home) }

    func home(_ home: HMHome, didAdd actionSet: HMActionSet) { structureChanged(Self.kind(of: actionSet), home) }
    func home(_ home: HMHome, didRemove actionSet: HMActionSet) { structureChanged(Self.kind(of: actionSet), home) }
    func home(_ home: HMHome, didUpdateNameFor actionSet: HMActionSet) { structureChanged(Self.kind(of: actionSet), home) }
    func home(_ home: HMHome, didUpdateActionsFor actionSet: HMActionSet) { structureChanged(Self.kind(of: actionSet), home) }
    func home(_ home: HMHome, didAdd trigger: HMTrigger) { structureChanged("automations", home) }
    func home(_ home: HMHome, didRemove trigger: HMTrigger) { structureChanged("automations", home) }
    func home(_ home: HMHome, didUpdateNameFor trigger: HMTrigger) { structureChanged("automations", home) }
    func home(_ home: HMHome, didUpdate trigger: HMTrigger) { structureChanged("automations", home) }

    /// An automation's own actions are listed with it, not with the scenes.
    private static func kind(of actionSet: HMActionSet) -> String {
        actionSet.actionSetType == HMActionSetTypeTriggerOwned ? "automations" : "scenes"
    }
}

extension HomeStore: @preconcurrency HMAccessoryDelegate {
    func accessory(_ accessory: HMAccessory, service: HMService, didUpdateValueFor characteristic: HMCharacteristic) {
        record(characteristic, of: accessory)
    }

    func accessoryDidUpdateReachability(_ accessory: HMAccessory) {
        readMissingIdentity(of: accessory)
        structureChanged("homes", home(of: accessory), accessory)
    }
    func accessoryDidUpdateName(_ accessory: HMAccessory) { structureChanged("homes", home(of: accessory), accessory) }
    /// A service's name is in `/homes`, and is what a service group shows.
    func accessory(_ accessory: HMAccessory, didUpdateNameFor service: HMService) { structureChanged("homes", home(of: accessory), accessory) }
    func accessoryDidUpdateServices(_ accessory: HMAccessory) {
        watch(accessory)
        structureChanged("homes", home(of: accessory), accessory)
    }
}
