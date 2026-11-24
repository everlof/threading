//
//  File.swift
//  
//
//  Created by Miguel de Icaza on 3/4/20.
//

import Foundation
#if !os(iOS) && !os(tvOS) && !os(Windows)

/**
 * APIs to assist in controlling a Unix pseudo-terminal from Swift.
 *
 *This provides a wrapper for
 * the libc `forkpty`API in the form of `fork(andExec:args:env:desiredWindowSize:` method,
 * `setWinSize` and `availableBytes`
 */
public class PseudoTerminalHelpers {
    private struct CStringArray {
        let base: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>
        let count: Int
    }

    private static func allocateCStringArray(_ strings: [String]) -> CStringArray? {
        let base = UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>.allocate(capacity: strings.count + 1)
        var initializedCount = 0

        for (index, string) in strings.enumerated() {
            guard let duplicated = strdup(string) else {
                for cleanupIndex in 0..<initializedCount {
                    free(base[cleanupIndex])
                }
                base.deallocate()
                return nil
            }
            base[index] = duplicated
            initializedCount += 1
        }

        base[strings.count] = nil
        return CStringArray(base: base, count: strings.count)
    }

    private static func freeCStringArray(_ array: CStringArray) {
        for index in 0..<array.count {
            free(array.base[index])
        }
        array.base.deallocate()
    }

#if os(macOS)
    /// How many descriptors one listing holds. The child lists again until nothing above standard
    /// error is left, so this bounds a pass, not how many are closed.
    private static let inheritedDescriptorPage = 256

    /// Closes every descriptor above standard error that the child inherited.
    ///
    /// `forkpty` copies the parent's whole descriptor table and `execve` keeps whatever is not
    /// close-on-exec, so an embedding app's sockets, pipes and open files reached every shell and
    /// everything it started. This runs between fork and exec: it allocates nothing (`listing`
    /// is the parent's) and makes only system calls, `proc_pidinfo` and `close`.
    private static func closeInheritedDescriptors(_ listing: UnsafeMutablePointer<proc_fdinfo>, capacity: Int) {
        let bytes = Int32(capacity * MemoryLayout<proc_fdinfo>.stride)
        while true {
            let filled = proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, listing, bytes)
            guard filled > 0 else { return }
            var closed = false
            for index in 0..<(Int(filled) / MemoryLayout<proc_fdinfo>.stride) where listing[index].proc_fd > STDERR_FILENO {
                _ = close(listing[index].proc_fd)
                closed = true
            }
            guard closed else { return }
        }
    }
#endif

    /**
     * This method both forks and executes the provided command under a Pseudo Terminal (pty)
     *
     * On macOS the child starts with standard input, output and error only: every other
     * descriptor the caller had open is closed before the command runs.
     * - Parameter andExec: the name of the executable to run
     * - Parameter args: arguments to be passed to the executable
     * - Parameter env: the environment variables for the child process
     * - Parameter desiredWindowSize: the window size that will be set on the pseudo terminal.
     *
     * - Returns: nil on error, or a tuple containing the process ID, and the file descriptor to the primary side of the newly created pseudo-terminal.
     */
    public static func fork (andExec: String, args: [String], env: [String], currentDirectory: String? = nil, desiredWindowSize: inout winsize) -> (pid: pid_t, masterFd: Int32)?
    {
        guard let cArgs = allocateCStringArray(args) else {
            return nil
        }
        guard let cEnv = allocateCStringArray(env) else {
            freeCStringArray(cArgs)
            return nil
        }
        guard let cExecutable = strdup(andExec) else {
            freeCStringArray(cEnv)
            freeCStringArray(cArgs)
            return nil
        }

        var cCurrentDirectory: UnsafeMutablePointer<CChar>?
        if let currentDirectory {
            guard let duplicatedCurrentDirectory = strdup(currentDirectory) else {
                free(cExecutable)
                freeCStringArray(cEnv)
                freeCStringArray(cArgs)
                return nil
            }
            cCurrentDirectory = duplicatedCurrentDirectory
        }

        defer {
            freeCStringArray(cArgs)
            freeCStringArray(cEnv)
            free(cExecutable)
            if let cCurrentDirectory {
                free(cCurrentDirectory)
            }
        }

        var master: Int32 = 0
#if os(macOS)
        // Allocated here, because the child may not allocate between fork and exec.
        let listing = UnsafeMutablePointer<proc_fdinfo>.allocate(capacity: inheritedDescriptorPage)
        defer { listing.deallocate() }
#endif

        let pid = forkpty(&master, nil, nil, &desiredWindowSize)
        if pid < 0 {
            return nil
        }
        if pid == 0 {
            // A GUI or test host may install signal handlers before launching a terminal.
            // The forked child inherits those dispositions, and a SIGTERM sent immediately
            // after `startProcess` can otherwise be consumed before exec resets caught signals.
            // Ignored dispositions even survive exec. A terminal child must begin with the
            // ordinary process defaults rather than its embedding application's handlers.
            _ = signal(SIGHUP, SIG_DFL)
            _ = signal(SIGINT, SIG_DFL)
            _ = signal(SIGQUIT, SIG_DFL)
            _ = signal(SIGTERM, SIG_DFL)
            _ = signal(SIGPIPE, SIG_DFL)
            _ = signal(SIGTSTP, SIG_DFL)
            _ = signal(SIGTTIN, SIG_DFL)
            _ = signal(SIGTTOU, SIG_DFL)
#if os(macOS)
            closeInheritedDescriptors(listing, capacity: inheritedDescriptorPage)
#endif

            if let cCurrentDirectory {
                _ = chdir(cCurrentDirectory)
            }
            
            _ = execve(cExecutable, cArgs.base, cEnv.base)
            _exit(127)
        }
        return (pid, master)
    }
    
    /**
     * Sets the window size of the underlying pseudo terminal.
     * - Parameter masterPtyDescriptor: a pseudo-terminal master file descriptor, as returned by fork(andExec:)
     * - Returns: the value from calling the ioctl
     */
    public static func setWinSize (masterPtyDescriptor: Int32, windowSize: inout winsize) -> Int32
    {
#if os(macOS)
        return ioctl(masterPtyDescriptor, TIOCSWINSZ, &windowSize)
#else
	return ioctl(masterPtyDescriptor, UInt(TIOCSWINSZ), &windowSize)
#endif
    }
    
    /**
     * Returns the number of available bytes to be read from the file descriptor
     */
    public static func availableBytes (fd: Int32) -> (status: Int32, size: Int32)
    {
        var size: Int32 = 0
        let status = ioctl (fd, 0x4004667f /* FIONREAD */, &size)
        return (status, size)
    }
}
#endif
