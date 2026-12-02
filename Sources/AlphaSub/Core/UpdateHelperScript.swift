import Foundation
import Darwin

/// The helper that swaps the app bundle once the app has quit (L7).
///
/// Every path reaches it as a positional argument — never spliced into the
/// script's text, where a quote or `$(…)` in a path was shell syntax — and it
/// logs to a per-user temporary file with a random name rather than a fixed
/// `/tmp/alphasub-update-<pid>.log` another account could plant a link at.
public enum UpdateHelperScript {

    /// `$1` PID to wait for, `$2` installed bundle, `$3` verified replacement,
    /// `$4` log file, `$5` program that launches the result.
    ///
    /// Quarantine: the replacement is verified (signature, Team ID,
    /// notarization) BEFORE this runs, so the attribute is removed the way
    /// Sparkle does it — after verification, never instead of it. A bundle
    /// downloaded by URLSession carries none anyway; removing it covers a
    /// zip that was.
    public static let text = #"""
    #!/bin/bash
    pid="$1"; dest="$2"; new="$3"; log="$4"; launch="$5"
    exec >> "$log" 2>&1
    echo "$(date): update helper started, waiting for PID $pid to exit"
    waited=0
    while kill -0 "$pid" 2>/dev/null; do
        sleep 0.5
        waited=$((waited + 1))
        if [ $waited -ge 60 ]; then
            echo "$(date): timed out waiting for PID $pid, forcing quit"
            kill -9 "$pid" 2>/dev/null
            sleep 1
            break
        fi
    done
    # Extra sleep so the OS fully releases file locks on the old binary.
    sleep 1
    echo "$(date): old process gone, moving old bundle aside"
    if ! mv -- "$dest" "$dest.old"; then
        echo "$(date): could not move old bundle aside — aborting"
        exit 1
    fi
    echo "$(date): copying new bundle into place"
    if ! /usr/bin/ditto "$new" "$dest"; then
        echo "$(date): ditto failed — restoring old bundle"
        rm -rf -- "$dest"
        mv -- "$dest.old" "$dest"
        exit 1
    fi
    /usr/bin/xattr -dr com.apple.quarantine "$dest" 2>/dev/null
    echo "$(date): launching new version"
    # -n: with another copy of the app running (a test build, a second
    # install), a plain `open` brings THAT one forward and the updated
    # bundle never starts.
    "$launch" -n "$dest"
    echo "$(date): cleaning up old bundle"
    rm -rf -- "$dest.old"
    rm -f -- "$0"
    echo "$(date): done"
    """#

    /// `/bin/bash` arguments that start the script detached (a background
    /// subshell, so it outlives the app), with its arguments as arguments.
    public static func launchArguments(script: URL, pid: Int32, installed: URL,
                                       replacement: URL, log: URL,
                                       launcher: String = "/usr/bin/open") -> [String] {
        ["-c", #"("$0" "$@" &)"#, script.path, String(pid), installed.path,
         replacement.path, log.path, launcher]
    }

    /// Writes the script (0700) and an empty log (0600) into `directory`,
    /// both under random names.
    public static func prepare(in directory: URL) throws -> (script: URL, log: URL) {
        let script = directory.appendingPathComponent("alphasub-update-\(UUID().uuidString).sh")
        let log = directory.appendingPathComponent("alphasub-update-\(UUID().uuidString).log")
        try PrivateFiles.write(Data(text.utf8), to: script)
        guard chmod(script.path, 0o700) == 0 else { throw POSIXError(.EPERM) }
        try PrivateFiles.write(Data(), to: log)
        return (script, log)
    }
}
