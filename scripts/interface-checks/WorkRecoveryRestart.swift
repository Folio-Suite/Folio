// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

// Debug-only consumer. Every writer is a separate process using disposable data.
import CoreData
import Darwin
import Foundation
@testable import WriteKit

@main enum WorkRecoveryRestart {
    static let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)

    static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw NSError(domain: "Restart", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    static func run(_ scenario: String, killed: Bool = false) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        process.arguments = [root.path, scenario]
        try process.run()
        process.waitUntilExit()
        try require(process.terminationReason == (killed ? .uncaughtSignal : .exit)
            && process.terminationStatus == (killed ? SIGKILL : 0), "Unexpected exit in \(scenario)")
    }

    static func interrupt() -> Never {
        kill(getpid(), SIGKILL)
        exit(2)
    }

    // Keep the token and fingerprint intact while destroying its accepted outcome.
    static func damageEvidence(at url: URL) throws {
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: try WorkStore.model())
        let store = try coordinator.addPersistentStore(
            ofType: NSSQLiteStoreType, configurationName: nil, at: url,
            options: [NSSQLitePragmasOption: ["journal_mode": "DELETE"]])
        defer { try? coordinator.remove(store) }
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        try context.performAndWait {
            let receipts = try context.fetch(WorkHistoryReceiptRecord.fetchRequest())
            guard receipts.count == 1, let receipt = receipts.first, receipt.accepted else {
                throw WorkHistoryError.invalidPackage
            }
            receipt.evidence = Data("Damaged".utf8)
            try context.save()
        }
    }

    @MainActor static func main() async {
        do { try await check() } catch {
            print("Recovery check failed:", error)
            exit(1)
        }
    }

    @MainActor static func check() async throws {
        let store = WorkRecoveryStore(directory: root.appendingPathComponent("Copies"))
        let asset = root.appendingPathComponent("Figure.dat")
        let original = root.appendingPathComponent("Original.flwrbundle")
        let bytes = Data("An irreplaceable figure".utf8)
        let scenario = CommandLine.arguments.last!
        switch scenario {
        case "all":
            let source = Work()
            let writer = try source.enableHistory()
            try await writer.reconcile()
            try source.fileWrapper().write(to: original, options: .atomic, originalContentsURL: nil)
            try await writer.close()
            for point in ["beforeHostSave", "afterHostSave", "afterFinalization", "damagedEvidence"] {
                try run(point, killed: true)
                try run("later")
                switch point {
                case "beforeHostSave": try run("unresolved")
                case "damagedEvidence": try run("damaged")
                default: try run("recover")
                }
                try require(try store.interruptedWorks().isEmpty, "Resolved copy still offered")
                let saved = try Work(contentsOf: original)
                try require(saved.resources.isEmpty, "Saved original was modified")
                try await saved.history?.close()
                print("Passed", point)
            }
        case "active":
            try require(try store.interruptedWorks().isEmpty, "Live writer offered for recovery")
        case "later":
            try require(try store.interruptedWorks().count == 1, "Interrupted copy missing")
        case "beforeHostSave", "afterHostSave", "afterFinalization", "damagedEvidence":
            let untitled = scenario == "afterFinalization"
            let work = try untitled ? Work() : Work(contentsOf: original)
            let history = try store.track(work, named: untitled ? nil : original.lastPathComponent)
            try await history.reconcile()
            try bytes.write(to: asset)
            history.interruptionProbe = { point in
                if point.rawValue == scenario { interrupt() }
            }
            try await history.importResource(from: asset)
            try require(scenario == "afterFinalization" || scenario == "damagedEvidence", "Missed host boundary")
            try run("active")
            interrupt()
        case "unresolved", "damaged", "recover":
            let copies = try store.interruptedWorks()
            guard copies.count == 1, let copy = copies.first else { throw WorkHistoryError.invalidPackage }
            try FileManager.default.removeItem(at: asset)
            if scenario != "recover" {
                let host = root.appendingPathComponent("Copies/\(copy.id.uuidString)/Data/Host/Work.sqlite")
                if scenario == "damaged" { try damageEvidence(at: host) }
                var refused = false
                do { _ = try await store.recover(copy) } catch { refused = true }
                try require(refused, "Invalid receipt admitted in \(scenario)")
                let snapshot = try WorkStore.readStore(at: host)
                let expected = scenario == "damaged" ? 1 : 0
                try require(snapshot.revision == Int64(expected) && snapshot.resourceMembership?.count == expected,
                            "Unresolved receipt changed import state")
                try require(try store.interruptedWorks().count == 1, "Lost unresolved evidence")
                try store.discard(copy)
                return
            }
            let work = try await store.recover(copy)
            guard let history = work.history, let resource = work.resources.first else {
                throw WorkHistoryError.invalidPackage
            }
            try require(history.canSave && history.revision == 1 && work.resources.count == 1,
                        "Import was not recovered exactly once")
            try run("active")
            let export = root.appendingPathComponent(UUID().uuidString)
            try work.exportResource(withIdentifier: resource.identifier, to: export)
            try require(try Data(contentsOf: export) == bytes, "Wrong resource contents")
            try await history.undo()
            try require(work.resources.isEmpty && !history.canUndo, "Wrong Undo depth")
            try await history.redo()
            try require(work.resources == [resource], "Redo lost the resource")
            let mark = history.recoverySaveMarker
            let url = root.appendingPathComponent(UUID().uuidString)
            try work.fileWrapper().write(to: url, options: .atomic, originalContentsURL: nil)
            try history.didPublishRecoverySave(mark, named: url.lastPathComponent)
            try await history.close()
            let reopened = try Work(contentsOf: url)
            try await reopened.history?.reconcile()
            try require(reopened.resources == [resource], "Published recovery changed on reopen")
            try await reopened.history?.close()
        default: throw WorkHistoryError.invalidPackage
        }
    }
}
