import Foundation

/// A terminal and its queue client must address the same app-server. The ordinary Codex TUI
/// embeds one when per-session config overrides exclude it from the shared daemon.
enum CodexTerminalLaunch {
    static let directory = "/tmp/threading-codex-\(getuid())"

    /// Every line the supervisor itself prints starts with this, so a captured screen tells its
    /// account apart from Codex's.
    static let messagePrefix = "Threading:"

    /// How long the supervisor waits for the server's socket: attempts × interval.
    static let serverReadyAttempts = 200
    static let serverReadyInterval = "0.05"

    /// How much of the server's log a failure prints, so the reason and Codex's own last line
    /// still fit in the captured tail of the screen.
    static let logTailLines = 5
    static let logTailWidth = 240

    static func socketPath(for sessionID: SessionID) -> String {
        "\(directory)/\(sessionID.uuidString.lowercased()).sock"
    }

    /// The private server's standard error, kept beside its socket and replaced on each launch.
    /// It used to go to `/dev/null`, which is how a server that refused its own flags left a
    /// chat that "stopped right after starting" with nothing on screen.
    static func logPath(forSocket socketPath: String) -> String {
        (socketPath as NSString).deletingPathExtension + ".log"
    }

    /// Resolution happens before wrapping so both processes use the selected installation.
    /// The env/account prefix remains outside the long-lived shell: no credential enters its
    /// script or argv. The PTY owns the supervisor, server and TUI as one process group.
    static func wrap(_ command: ShellCommand, server: ShellCommand, socketPath: String,
                     store: ManagedAgentRuntimeStore?) -> ShellCommand {
        let resolved = store?.resolve(command) ?? (command, [:])
        let server = store?.resolve(server).command ?? server
        guard let executable = resolved.0.executableWord else { return command }
        let wrapped = resolved.0.replacingExecutable(with: "/bin/sh", arguments: [
            "-c", script(server: server, socketPath: socketPath), "threading-codex", executable
        ])
        guard !resolved.1.isEmpty else { return wrapped }
        var environment = ShellCommand(word: "env")
        for key in resolved.1.keys.sorted() { environment.append(word: "\(key)=\(resolved.1[key]!)") }
        environment.append(contentsOf: wrapped)
        return environment
    }

    /// The supervisor. Every way it can end before Codex runs says why, on the terminal, under
    /// `messagePrefix`: the screen is what a launch failure captures, and a bare `exit 1` there
    /// was a failure with no words at all. A server that dies or never opens its socket also
    /// shows the tail of its own log, and so does a Codex that exits inside the window a launch
    /// failure is measured by.
    ///
    /// A leftover socket is replaced, as it always effectively was: the probe meant to refuse a
    /// live one (`nc -z -U`) answers "not listening" for a listening socket on macOS, so the
    /// refusal it guarded never ran.
    static func script(server: ShellCommand, socketPath: String) -> String {
        let directory = (socketPath as NSString).deletingLastPathComponent
        // All variable input remains a quoted shell word, including the server invocation.
        var assignDirectory = ShellCommand(word: "set")
        assignDirectory.append(operator: .endOfOptions)
        assignDirectory.append(word: directory)
        assignDirectory.append(word: socketPath)
        assignDirectory.append(word: logPath(forSocket: socketPath))
        let locations = assignDirectory.source
        let readySeconds = Int((Double(serverReadyAttempts)
            * (Double(serverReadyInterval) ?? 0)).rounded())
        let youngSeconds = Int(SessionLaunchFailureDefaults.youngProcessWindow)
        return """
        threading_codex="$1"; shift
        threading_say() { printf '%s %s\\n' '\(messagePrefix)' "$1" >&2; }
        threading_fail() { threading_say "$1"; exit 1; }
        if ! "$threading_codex" app-server --help 2>/dev/null | /usr/bin/grep -q 'unix://PATH'; then
            exec "$threading_codex" "$@"
        fi
        if ! "$threading_codex" queue --help 2>/dev/null | /usr/bin/grep -q -- '--remote'; then
            exec "$threading_codex" "$@"
        fi
        threading_locations() { \(locations); threading_dir="$1"; threading_socket="$2"; threading_log="$3"; }
        threading_locations
        threading_show_log() {
            [ -s "$threading_log" ] || return 0
            threading_say "Last lines of Codex's server log, $threading_log:"
            threading_escape="$(printf '\\033')"
            /usr/bin/tail -n \(logTailLines) "$threading_log" \\
                | /usr/bin/sed "s/${threading_escape}\\[[0-9;]*m//g" \\
                | /usr/bin/cut -c 1-\(logTailWidth) >&2
        }
        umask 077
        [ ! -L "$threading_dir" ] && /bin/mkdir -p "$threading_dir" \\
            || threading_fail "Cannot create the private folder $threading_dir."
        threading_owner="$(/usr/bin/stat -f '%u:%Lp' "$threading_dir")"
        [ "$threading_owner" = "$(/usr/bin/id -u):700" ] \\
            || threading_fail "$threading_dir is $threading_owner (owner:mode), not $(/usr/bin/id -u):700."
        if [ -e "$threading_socket" ] || [ -L "$threading_socket" ]; then
            [ ! -L "$threading_socket" ] || threading_fail "$threading_socket is a symbolic link."
            /bin/rm -f "$threading_socket" || threading_fail "Cannot remove the old socket $threading_socket."
        fi
        threading_server=''
        threading_cleanup() {
            trap - EXIT HUP TERM
            if [ -n "$threading_server" ]; then
                kill "$threading_server" 2>/dev/null
                threading_stops=0
                while kill -0 "$threading_server" 2>/dev/null; do
                    threading_stops=$((threading_stops + 1))
                    [ "$threading_stops" -lt 40 ] || { kill -KILL "$threading_server" 2>/dev/null; break; }
                    sleep 0.05
                done
                wait "$threading_server" 2>/dev/null
            fi
            /bin/rm -f "$threading_socket"
        }
        trap threading_cleanup EXIT
        trap 'exit 143' HUP TERM
        \(server.source) </dev/null >/dev/null 2>"$threading_log" &
        threading_server=$!
        threading_attempt=0
        while [ ! -S "$threading_socket" ]; do
            if ! kill -0 "$threading_server" 2>/dev/null; then
                wait "$threading_server"; threading_status=$?; threading_server=''
                threading_say "Codex's server exited with status $threading_status before the chat could connect."
                threading_show_log
                exit 1
            fi
            threading_attempt=$((threading_attempt + 1))
            if [ "$threading_attempt" -ge \(serverReadyAttempts) ]; then
                threading_say "Codex's server did not open its socket within \(readySeconds) seconds."
                threading_show_log
                exit 1
            fi
            sleep \(serverReadyInterval)
        done
        threading_started="$(/bin/date +%s)"
        "$threading_codex" --remote "unix://$threading_socket" --cd "$PWD" "$@"
        threading_status=$?
        if [ "$threading_status" -ne 0 ] \\
            && [ $(( $(/bin/date +%s) - threading_started )) -lt \(youngSeconds) ]; then
            threading_say "Codex exited with status $threading_status right after starting."
            threading_show_log
        fi
        exit "$threading_status"
        """
    }
}
