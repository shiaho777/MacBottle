//
//  GameDownload.swift
//  MacBottleKit
//
//  This file is part of Whisky.
//
//  Whisky is free software: you can redistribute it and/or modify it under the terms
//  of the GNU General Public License as published by the Free Software Foundation,
//  either version 3 of the License, or (at your option) any later version.
//
//  Whisky is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY;
//  without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
//  See the GNU General Public License for more details.
//
//  You should have received a copy of the GNU General Public License along with Whisky.
//  If not, see https://www.gnu.org/licenses/.
//

import Foundation

final class GameDownload: NSObject, URLSessionDownloadDelegate {
    private let lastPercent = LockedBox(-1)
    let limit: Int64
    let progress: @Sendable (Double) -> Void

    init(limit: Int64, progress: @escaping @Sendable (Double) -> Void) {
        self.limit = limit
        self.progress = progress
    }

    static func allowed(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.fragment == nil,
              url.port == nil || url.port == 443 else { return false }
        return host.contains(".") && !host.hasSuffix(".local") && !host.allSatisfy { $0.isNumber || $0 == "." }
    }

    static func fetch(_ url: URL, limit: Int64,
                      progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        guard allowed(url) else { throw GamePackageError.download }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 45
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let delegate = GameDownload(limit: limit, progress: progress)
        let (file, response) = try await session.download(for: URLRequest(url: url), delegate: delegate)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let final = http.url, allowed(final),
              let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size > 0, size <= limit else {
            try? FileManager.default.removeItem(at: file)
            throw GamePackageError.download
        }
        return file
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        guard let url = request.url, Self.allowed(url) else { return nil }
        return request
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {}

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesWritten <= limit, totalBytesExpectedToWrite <= limit else {
            downloadTask.cancel()
            return
        }
        let percent = Int(Double(totalBytesWritten) / Double(limit) * 100)
        let changed = lastPercent.withLock { last in
            guard percent > last else { return false }
            last = percent
            return true
        }
        if changed { progress(Double(percent) / 100) }
    }
}

public struct GameTransfer: Codable, Identifiable, Sendable {
    public enum Status: String, Codable, Sendable {
        case waiting, active, completed, cancelled, failed, interrupted

        public var unfinished: Bool { self == .waiting || self == .active }
    }

    public let id: UUID
    public let game: CatalogGame
    public let started: Date
    public var status: Status
    public var message: String?

    public init(game: CatalogGame) {
        id = UUID()
        self.game = game
        started = Date()
        status = .waiting
    }

    public static var historyURL: URL { GameCatalog.root.appending(path: "downloads.json") }

    public static func load(at file: URL = historyURL) -> [Self] {
        guard let data = try? Data(contentsOf: file),
              var jobs = try? JSONDecoder().decode([Self].self, from: data) else { return [] }
        for index in jobs.indices where jobs[index].status.unfinished {
            jobs[index].status = .interrupted
        }
        return jobs
    }

    public static func save(_ jobs: [Self], at file: URL = historyURL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(jobs).write(to: file, options: .atomic)
    }
}
