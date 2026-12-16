public import AppModels
public import Foundation

public actor ClassificationDiskCache {
    private struct CachePayload: Codable {
        var records: [String: GalleryClassificationRecord]
    }

    private let baseDirectory: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(baseDirectory: URL? = nil) {
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else {
            let cachesURL = FileManager.default
                .urls(for: .cachesDirectory, in: .userDomainMask)
                .first ?? FileManager.default.temporaryDirectory
            self.baseDirectory = cachesURL.appending(path: "ClassificationCache", directoryHint: .isDirectory)
        }
    }

    public func loadRecords(
        host: GalleryHost,
        accountPartition: String,
        gids: [String]? = nil,
        now: Date = .now
    ) -> [String: GalleryClassificationRecord] {
        let fileURL = recordFileURL(host: host, accountPartition: accountPartition)
        guard FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)) else {
            return [:]
        }
        let data: Data
        let payload: CachePayload
        do {
            data = try Data(contentsOf: fileURL)
            payload = try decoder.decode(CachePayload.self, from: data)
        } catch {
            return [:]
        }

        let requestedGids = gids.map(Set.init)
        var validRecords = [String: GalleryClassificationRecord]()
        for (gid, record) in payload.records {
            if let requestedGids, !requestedGids.contains(gid) {
                continue
            }
            guard record.algorithmVersion == GalleryClassificationRecord.currentAlgorithmVersion,
                  record.verdict.isFinalDecision,
                  now.timeIntervalSince(record.updatedDate) < GalleryClassificationRecord.defaultTTL
            else {
                continue
            }
            validRecords[gid] = record
        }
        return validRecords
    }

    public func upsert(
        records newRecords: [String: GalleryClassificationRecord],
        host: GalleryHost,
        accountPartition: String,
        now: Date = .now
    ) {
        guard !newRecords.isEmpty else { return }
        var merged = loadRecords(host: host, accountPartition: accountPartition, now: now)
        for (gid, record) in newRecords where record.verdict.isFinalDecision {
            merged[gid] = record
        }
        write(records: merged, host: host, accountPartition: accountPartition)
    }

    public func clearAll() {
        guard FileManager.default.fileExists(atPath: baseDirectory.path(percentEncoded: false)) else {
            return
        }
        do {
            try FileManager.default.removeItem(at: baseDirectory)
        } catch {
            // Best-effort cleanup on logout or user clear action.
        }
    }

    private func write(
        records: [String: GalleryClassificationRecord],
        host: GalleryHost,
        accountPartition: String
    ) {
        let fileURL = recordFileURL(host: host, accountPartition: accountPartition)
        let directory = fileURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try encoder.encode(CachePayload(records: records))
            try data.write(to: fileURL, options: .atomic)
        } catch {
            // Disk cache persistence is advisory and never blocks UI state.
        }
    }

    private func recordFileURL(host: GalleryHost, accountPartition: String) -> URL {
        baseDirectory
            .appending(path: host.abbr, directoryHint: .isDirectory)
            .appending(path: accountPartition, directoryHint: .isDirectory)
            .appending(path: "records.json", directoryHint: .notDirectory)
    }
}
