import Foundation

/// Who still needs a sound file that was extracted for exports alone.
///
/// Export Video reads a DCP's sound from a 24-bit file of its own — the six
/// channels of a 5.1 or the stereo mix — beside the 16-bit files the player
/// listens to. For a feature's 5.1 that file is eight gigabytes, and nothing
/// else reads it: left in the media cache it stayed until the cache's own
/// limits took it, days later, and each feature exported added its own.
///
/// A job takes the file when it is queued and gives it back when it ends, is
/// cancelled or is removed. The file is deleted when the last job gives it
/// back, so a job waiting behind another of the same composition does not
/// have to extract it again. Held in one place for the whole process: two
/// export windows may queue the same composition.
///
/// A file nobody took is never removed here. The player's 16-bit files are
/// never taken: they are the player's.
///
/// What this does not see: the other app, which shares the media cache. Two
/// apps exporting the same composition with the same sound at the same time
/// each keep their own count, and the first to end removes the file. A job
/// already reading it keeps it open and is not touched; one about to open it
/// fails and says so, and one still waiting extracts its own. And an app
/// quit under a render gives nothing back: `DCPMediaExtractor.sweepCache`
/// takes such a file after a day.
enum ExportSoundLease {
    private static let lock = NSLock()
    /// Standardised path of the file → the jobs that hold it.
    private static var holders: [String: Set<UUID>] = [:]

    /// The file's folder made standard, then its name. Not the whole path
    /// made standard: a file is taken before it exists and given back after,
    /// and for some paths that does not spell the same both times.
    private static func key(_ url: URL) -> String {
        url.deletingLastPathComponent().standardizedFileURL
            .appendingPathComponent(url.lastPathComponent).path
    }

    static func take(_ url: URL, for job: UUID) {
        lock.lock(); defer { lock.unlock() }
        holders[key(url), default: []].insert(job)
    }

    /// `job` no longer needs the file. Removes it when no other job holds it,
    /// and says whether it did. A job that never took the file changes nothing.
    ///
    /// The file is removed before anyone else can take it: a job queued at
    /// that very moment waits here, then finds no file and extracts its own,
    /// instead of being handed one that is on its way out.
    @discardableResult
    static func giveBack(_ url: URL, for job: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let path = key(url)
        guard var jobs = holders[path], jobs.remove(job) != nil else { return false }
        holders[path] = jobs.isEmpty ? nil : jobs
        guard jobs.isEmpty else { return false }
        // The file as it was taken, however this caller spells its path.
        return (try? FileManager.default.removeItem(atPath: path)) != nil
    }

    /// How many jobs hold the file.
    static func holderCount(of url: URL) -> Int {
        lock.lock(); defer { lock.unlock() }
        return holders[key(url)]?.count ?? 0
    }
}

/// What one export queue holds for its jobs.
///
/// The queue lives with its window. A job that is running outlives it — the
/// render goes on — and gives its sound back when it ends; the jobs that were
/// still waiting never run, and theirs is given back here, when the last of
/// the queue and of its running job lets go of this object. Without that a
/// window closed over a waiting job kept the file for as long as the app ran.
final class ExportSoundHolds: @unchecked Sendable {
    private let lock = NSLock()
    private var held: [UUID: URL] = [:]

    func take(_ url: URL, for job: UUID) {
        lock.lock(); defer { lock.unlock() }
        // A job holds one file. Taken before it is recorded: a give-back
        // that runs in between would find nothing to give back.
        ExportSoundLease.take(url, for: job)
        if let earlier = held.updateValue(url, forKey: job), earlier != url {
            ExportSoundLease.giveBack(earlier, for: job)
        }
    }

    /// The job is over, or will never run.
    func giveBack(_ job: UUID) {
        lock.lock()
        let url = held.removeValue(forKey: job)
        lock.unlock()
        if let url { ExportSoundLease.giveBack(url, for: job) }
    }

    /// The file held for `job`, if it holds one.
    func sound(of job: UUID) -> URL? {
        lock.lock(); defer { lock.unlock() }
        return held[job]
    }

    deinit {
        for (job, url) in held { ExportSoundLease.giveBack(url, for: job) }
    }
}
