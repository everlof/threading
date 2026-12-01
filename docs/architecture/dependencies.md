# Dependencies

The application dependency boundaries and the seams in each that are ours.

Part of the [CLAUDE.md](../../CLAUDE.md) index.

- **ThreadingDomain** (local, ours): the Foundation-only identity kernel shared by future
  persistence, runtime, application, and UI modules.
  - Location: `./Packages/ThreadingDomain/`; it has no package dependencies.
  - The public types preserve the application's established single-value Codable shapes and typed
    identity domains. `Sources/Threading/Models/Identifiers.swift` contains temporary migration
    aliases, not a second implementation.
  - `scripts/check_module_boundaries.py` rejects UI or system-framework imports. Add only stable
    records, capabilities, and outcomes that can remain Foundation-only.

- **ThreadingPTYHostKit** (local, ours): the wire contract between the app and the future
  `threading-ptyd` PTY host — framing, control frames, the version gate, and `RemoteRingBuffer`.
  - Location: `./Packages/ThreadingPTYHostKit/`; it depends only on `ThreadingDomain`.
  - The dependency floor is the point. A daemon that owns a session's `forkpty` child and nothing
    else cannot be allowed to reach the app's stores, themes or terminal emulation, so the package
    both ends link is Foundation-only and `scripts/check_module_boundaries.py` holds it there.
  - `RemoteRingBuffer` lives here rather than beside the remote mirror because both processes need
    the same ring; the mirror uses it through the package, unchanged. See
    [`pty-host.md`](pty-host.md).

- **WebRTC** (remote, prebuilt): native ICE/STUN/TURN, DTLS/SCTP and ordered data channels for
  hosted Mac-to-iOS remote access.
  - Location: exact SwiftPM version `150.0.0`, package revision
    `6ed87f05368632f71dc95c89c14c051561710925`, wrapped only by
    `Packages/ThreadingPeerTransport/`.
  - The binary archive is pinned by SwiftPM checksum
    `f9890492b0016e4c88ab20f07867b8b420054caedc8a692b2ec6ac041f3cf6b2`. The upstream release
    identifies WebRTC source commit `1f975dfd761af6e5d76d28333191973b258d82a8`; those values must
    be reviewed together on every update.
  - Do not advance a pin from the repository manifest alone. Upstream's `151.0.0` tag referenced
    a release archive that had not been published when it was pinned, so clean builds failed while
    cached builds hid the problem. Confirm the exact release and archive both exist before changing
    this pin.
  - **The bounded transport is ours.** Feature code never sees WebRTC objects. The package owns
    signaling frames, trickle candidate limits, channel and byte high-water marks, stream
    multiplexing, listener replacement, reconnect and shutdown. The Mac and iOS apps see only
    loopback TCP endpoints, preserving the existing remote protocol and its authorization.
    A receive after RESET consults the same bounded retired-stream record used to ignore late
    frames. It reports `streamClosed`, just as an already waiting receive does; actor scheduling
    must not turn a known closed socket into an unknown stream.
  - The framework contains standards-based DTLS/SRTP cryptography. Keep the iOS export-compliance
    declaration and the WebRTC legal notice in sync with this dependency; do not revert to a
    system-crypto-only declaration.
  - This is a community binary distribution of Google's source. Before changing the pin, verify
    the package revision, release source commit, SwiftPM/archive checksum, license, privacy
    manifest, OSV result, GitHub advisories, supported deployment slices and both app builds.

- **TimberLineParser** (vendored, ours outright): timestamp and level detection for log lines
  - Location: `./Packages/Vendor/TimberLineParser/` (vendored source, not a submodule)
  - Origin: `~/mjukis/projects/timber`, a macOS log viewer that is not released and is not going to
    be. Taken rather than depended on, for the same reason as SwiftTerm: one build system, and the
    source is ours to change.
  - Used by `DeviceLogsPlugin`. Its platform floor was macOS 14 and carried no `@available(macOS 14)`
    anywhere, so it is 13 here; the package builds and its 68 tests pass there.
  - `LazyLogDocument` and its mutable lazy-line metadata belong to the main actor. Background
    parsing snapshots the callbacks before dispatch, reads immutable `DataHolder` bytes, and
    returns Sendable log values; it never reads or mutates a document from its worker. The
    legacy synchronous loader remains explicit, while normal full loading keeps file/scan/parse
    work off main.
  - **Two answers, not one.** `DeviceLogRow.time` is the characters the line wrote, which is what
    someone checking a timestamp wants. `DeviceLogRow.timestamp` is an instant that sorts and
    subtracts, which is what a range query wants. Do not use the instant to draw the column: a
    stamp that names an offset does not round-trip through UTC, and one that names none never did.
  - **Four fixes were made to this source, all measured.** They are ours to make and worth knowing
    about if the upstream copy is ever diffed:
    1. A stamp naming no zone was read with `TimeZone.current.secondsFromGMT()` *cached at load* —
       the offset now, not at the stamp's instant. A January line parsed in September came out an
       hour adrift, and the same file parsed either side of a DST change gave two answers. Naive
       stamps are read as UTC by convention now: the same line always parses to the same instant,
       two lines order correctly, and the result formats back to the characters written.
    2. The simple-datetime reader stopped at the fraction and **discarded a trailing offset**.
       `log stream --style=ndjson` writes `2026-09-01 21:13:45.282914+0200`, so every simulator and
       device row landed two hours from the instant it names.
    3. The syslog reader **dropped fractional seconds**. `idevicesyslog` writes six digits, so every
       row inside a busy second collapsed onto one instant and stopped ordering.
    4. `LogLevel` had five levels and no Apple vocabulary, so `Notice`, `Fault`, `Critical`, `Alert`
       and `Emergency` all detected as `unknown` — a fault read as no level at all. Both
       vocabularies are in the enum now, with one `severity` ordering across them.
  - Its `SIMDLineScanner` header claims ~2.5 GB/s. Measured here it is **0.19 GB/s** — ~25 ms for
    5 MB, holding across three line lengths and three `Data` shapes, median of nine Release runs.
    Fast enough for a log stream, and not the number in the comment.

- **SwiftTerm** (local fork): Terminal emulation engine handling VT100/xterm, ANSI parsing, PTY communication
  - Location: `./Packages/Vendor/SwiftTerm/` (vendored source in the main repository, not a git submodule)
  - Upstream: https://github.com/migueldeicaza/SwiftTerm
  - Fork: https://github.com/everlof/SwiftTerm, reconciled at `a912510` against upstream
    `main` at `58224a7`. The vendored source tree matches that revision; Git metadata, build
    output and ignored generated cache artifacts are not copied into the application repository.
  - **This is our fork** - feel free to modify SwiftTerm source code directly to implement features or fix bugs. The iOS folder is excluded on macOS builds.
  - **An iPhone finger has no hover phase.** `acceptsUnhoveredLinkTap` is an opt-in iOS seam for
    host-validated detected URLs and OSC 8 hyperlinks, used only by the single-tap path. Threading
    admits HTTP(S) links and its validated `itms-services` install command; unrelated text keeps
    the normal TUI and selection routes. The touch route respects disabled/explicit-only link
    reporting and modifier requirements, and preserves OSC 8 parameters. Output/replay never
    opens a link. Implicit URL lookup includes the install scheme
    and caps both soft-wrap and heuristic-wrap traversal at 256 rows / 16,384 cells before
    constructing its text map. A line exceeding the bound is refused rather than partially
    decoded into a truncated install URL. Work happens once per tap, not once per output frame.
  - **Recent-text readers release the terminal lock before decoding.** The view's attachment
    reader copies an owned `RecentBufferTextSnapshot`, then trims cells, converts Unicode and
    joins logical lines on its caller's worker. A worker holding `TerminalLock` throughout those
    operations still blocks input and rendering. Capture considers at most 4,096 newest rows
    and 262,144 packed cells, excluding known blank tails; the text byte budget applies separately.
    One copy of the bounded grapheme lookup prefix retains immutable scalar arrays, with no live
    arena or buffer reference; per-row dictionaries recreated a long lock hold on Unicode-heavy
    screens. A logical line cut by either budget is omitted. Keep the current-screen reread and absolute-row
    cursor rules when re-syncing, and keep conversion outside the synchronized owner boundary.
  - **Shared-memory calls cross a fixed C seam.** Darwin declares `shm_open` variadically, so
    a Swift `@_silgen_name` declaration with a fixed mode argument does not follow its C varargs
    ABI. That created Kitty test images with incorrect permissions and refused the subsequent
    read. `SwiftTermPOSIX` owns the fixed C wrapper on every platform; the shared-memory fixture
    checks the exact owner-only permissions as well as image delivery and unlinking.
  - **A forced Metal frame waits for the previous GPU frame.** `drawMetalFrameNow` suspends the
    CPU render loop and uses the renderer's bounded idle wait before submitting its snapshot.
    Suspending the loop alone leaves the GPU's frame permit occupied, so a terminal remounted
    immediately after releasing its glow could silently skip the requested reallocation.
  - **A view stacked over the terminal never takes a click.** AppKit makes the view a click
    lands on first responder only if that view accepts it. The Metal surface covers the whole
    terminal, so while it answered `hitTest(_:)` a glowing terminal could not be clicked back
    into focus. `TerminalMetalLayerView` and `TerminalMTKView` return nil, as the caret, the
    progress bar and the overlay scroller indicator already did. `TerminalGlowRendererTests`
    clicks both surfaces through a window.
  - **BiDi cache identities outlive their keys.** A bare buffer address can be reused after a
    terminal is released, letting a new Arabic row inherit an old Hebrew row's unshaped layout.
    Paragraph keys retain `BufferRef`, which retains no scrollback, and both cache levels retain
    their immutable font identity. The existing 256-entry ceilings still bound them. Alternating
    short-lived Hebrew/Arabic terminals reproduces the old failure; a separate assertion proves
    the cache does not retain the buffer itself.
  - **Use upstream's implementation when it has one.** This reconciliation removes our former
    copies of colour-scheme reporting, hidden-normal-buffer reflow, output-stable selection and
    local-process lifecycle/draining. Those are now upstream code, not downstream seams. The
    remaining fork delta is the embedding surface and behavior described below, plus the bounded
    wheel-routing and recent-buffer changes still proposed upstream in
    [#657](https://github.com/migueldeicaza/SwiftTerm/pull/657) and
    [#654](https://github.com/migueldeicaza/SwiftTerm/pull/654).
  - **The build-info generator waits for its termination callback.** In the Swift 6.3.2 Linux
    container, `Process.waitUntilExit()` remained in its run loop after Git exited 128 and was
    reaped (the copied worktree pointed to metadata outside the mount). Registering a semaphore
    notification before launch avoids that wait path while preserving exit-status checks. The
    disposable `Platforms/Linux/tests/build_info_smoke.py` fixture checks unavailable metadata,
    a clean tagged repository and a dirty repository on Linux and macOS; metadata failure must
    remain an unavailable value rather than holding the build indefinitely after process exit.
  - **The scroller seam is ours.** `MacTerminalView.installScroller` lets the embedding app
    replace only the visible `NSScroller`; SwiftTerm immediately restates its target, action,
    geometry and current scroll position and continues updating that instance. Threading uses
    this to install `ThemedScroller` with backdrop ink while retaining SwiftTerm's legacy-style
    column and all of its scrolling behavior. The scroller is a bare `NSScroller` in a plain
    view rather than a scroll view's, so nothing upstream fades it — AppKit's own drawing
    answers that by painting nothing at all, and a scrollbar that *does* draw has to hide
    itself. `ThemedScroller` carries that fade; see
    [`themes.md`](themes.md).
  - **The mouse seam is ours.** A tap on iOS reported xterm button 1 — the *middle* button —
    where the Mac passes `NSEvent.buttonNumber` and sends 0 for a left click, so a phone pressed
    something no TUI answers. `singleTap` was also gated on the view holding the keyboard, which
    spent the first tap after a dismissal on taking it back; a tap over a mouse-tracking program
    now goes through the public `forwardTap(at:)` regardless of focus and leaves focus alone,
    since taking the keyboard would cover the thing just clicked. `Terminal.mouseProtocol` is
    public alongside `mouseMode` so a mirrored session can *state* both to a second renderer —
    see [`../REMOTE_ACCESS.md`](../REMOTE_ACCESS.md), where the ring cannot be relied on to carry
    the arming sequence.
    Mac mouse fixtures observe callbacks through `DispatchQueue.main`, including each bounded
    poll of a deferred semantic click. Yielding only actor jobs can leave the coalescing timer
    behind a busy actor queue and report a false timeout in the full package suite. The queue
    barrier preserves the existing one-second bounds and waits for the actual callback owner.
  - **The accessory-key encoder seam is ours.** `Terminal.encodedFunctionalKey` exposes the same
    DECCKM- and kitty-aware functional-key encoder used by SwiftTerm's own keyboard paths. The
    app's customizable touch caps know both touch-down and touch-up, so when a TUI requests event
    types they send the negotiated press and release rather than a hard-coded legacy press. Keep
    this narrow seam instead of exporting the encoder's event model or duplicating its function-
    key tables in app chrome.
  - **The local-process lifecycle is upstream.** `LocalProcess` and its lifecycle tests match
    upstream byte for byte. Upstream launches through `forkpty`, publishes and reaps the exact
    child PID, drains readable output before reporting termination, and prevents an old process's
    callbacks from leaking into its replacement. It also exposes `windingDown`: after `running`
    becomes false but before the termination callback, `startProcess` still refuses a replacement.
    Threading treats either state as occupied and performs its deferred relaunch from that callback.
    Do not restore our former lifecycle copy when resyncing. Threading still owns that higher-level
    deferred relaunch decision, and the remote window-size delivery seam below remains ours.
  - **The child's descriptors are ours** (2026-11-24). On macOS `PseudoTerminalHelpers.fork`
    closes every descriptor above standard error in the child before `execve`, listing them with
    `proc_pidinfo` into a buffer the parent allocated, since nothing may allocate between fork and
    exec. Upstream's child kept every descriptor the app had not marked close-on-exec: two login
    shells held the Face ID approvals listener, cache files, pipes and `project-activity.json`.
    Keep this when resyncing; `TerminalChildDescriptorTests` is the regression test. Linux still
    inherits as upstream does, and `threading-ptyd` has its own `forkpty` and its own
    close-on-exec discipline.
  - **The managed-grid seam is ours**, on both platforms. `TerminalView.shouldApplyFrameSizeChange`
    is consulted at the top of `processSizeChange`, *before* the emulator is touched, so a view
    whose grid does not follow its pixel size can refuse a frame-driven resize outright. The
    later `LocalProcessTerminalView.shouldApplyProcessSizeChange` is not a substitute: by the
    time it answers, `terminal.resize` has already reflowed the buffer, and putting the grid back
    runs SwiftTerm's resize path, which ends in `softReset()`. That cost a remote-controlled
    session its scrolling region on every layout pass — see [`../REMOTE_ACCESS.md`](../REMOTE_ACCESS.md).
    Font assignment belongs to this seam as well: iOS `resetFont()` must call
    `processSizeChange` rather than `resize` directly, then refresh drawing and scroll geometry
    even when a managed grid refuses the proposed row/column change. This lets a view-only phone
    enlarge cells without reflowing the Mac-owned grid, while an interactive phone still updates
    its PTY lease. Keep both hooks and the `resetFont` routing when re-syncing: one gates the
    renderer, the other gates the PTY.
  - **Hidden normal-buffer reflow is upstream.** A resize while the alternate buffer is active
    resizes only that live buffer; SwiftTerm reconciles the normal buffer to the current grid when
    it is restored. That preserves its scrollback and saved cursor without paying to reflow
    content that is not being shown. The fork uses upstream's implementation and tests unchanged.
  - **Snapshot origin is an embedding seam.** `terminalStateSnapshot(origin: .liveScreen)` copies
    one grid from `yBase` for remote replay and durable-session detach. Its default `.viewport`
    keeps diagnostic callers on `yDisp`. The live cursor must never accompany scrolled viewport
    rows in a replay: a one-row scroll makes subsequent typing land one row above its prompt.
    Both reads hold the existing parser lock and leave the local viewport and selection alone;
    choosing the origin adds no history scan. Keep this distinction when re-syncing.
  - **The window-size delivery seam is ours.** `LocalProcessTerminalView.sendWindowSize(_:)` is
    an `open` method the resize path routes through: `sizeChanged` reads `getWindowSize()`,
    updates the adapter's cached size, and then asks this seam to deliver it, taking its answer
    as "the resize happened" — which is what gates `processDelegate?.sizeChanged`. The default is
    exactly what the line it replaced did, `process.updateWindowSize(&size)`. It exists because a
    terminal whose child lives in another process has no `LocalProcess` to update and must emit a
    `resize` frame instead, and because `sizeChanged(source:newCols:newRows:)` is a
    `LocalProcessTerminalViewDelegate` requirement and therefore `public` rather than `open` —
    the alternative was swizzling or a base-class swap, which would re-litigate every fix
    `EmojiFixedTerminalView` carries. The whole `winsize` is passed, `ws_xpixel`/`ws_ypixel`
    included, because a program that asks for pixel dimensions is told zero if they are dropped
    in transit. Both grid gates above still run first, so a phone holding the grid keeps holding
    it whichever process owns the pty. The answer means **"this grid will reach the child"**
    rather than "the bytes have left": the default is a synchronous local ioctl where those are
    the same thing, and an out-of-process host records the wanted grid and converges on it, so a
    write it could not make now is still a resize that happens and only a link that is gone
    answers false. See [`pty-host.md`](pty-host.md).
  - **Selection survival is upstream; the iOS edit-menu surface is ours.** Upstream captures the
    selected content around each terminal feed and clears the range only when those cells changed,
    so ordinary output no longer erases a stable selection on either platform. The fork keeps the
    phone's host integration: a long press at UIKit's ordinary recognition duration selects the
    word under the finger and presents the menu on lift through `UIEditMenuInteraction` (iOS 16+,
    the shared menu controller before that), without taking first responder. A handle pan has a
    44-point target around its drawn knob and judges that target at touch-down, before the pan's
    recognition travel; it then moves the original endpoint by the finger's displacement, so the
    range neither jumps under the grip nor inherits a stale pivot. That recognizer gets first
    refusal over the local-scroll and mouse-reporting pans, but declines immediately away from a
    handle and never makes the long press wait. All of that routing is constant-time per touch.
    `extraSelectionMenuActions` lets the host add actions after Copy,
    `allowsPasteFromEditMenu` lets a view-only host drop Paste, and `selectionHandleColor` takes
    the terminal theme's cursor colour. Keep those downstream hooks when re-syncing; see
    [`../REMOTE_ACCESS.md`](../REMOTE_ACCESS.md).
  - **iOS terminal font sizing is bounded at the host.** `RemoteTerminalView` converts a pinch
    into whole-point steps from 9 through 24 and persists only the final value on the device.
    That bounds a continuous gesture to at most fifteen renderer/grid updates instead of one per
    touch sample. Command-key and accessibility actions share the same path. The gesture,
    limits, persistence and grid effects are deliberately host-owned because they govern the
    terminal viewport; extensions do not customize them.
  - **The bounded output pipeline is upstream.** `TerminalIOPipeline` uses one gather thread, one
    parser thread and a fixed four-slot ring on Darwin, with kernel PTY backpressure when the ring
    is full. Short interactive reads are delivered promptly; saturated output is gathered into a
    bounded batch before parsing. Shutdown and the termination path have an explicit bounded
    drain. The fork uses this implementation and its tests unchanged; do not reintroduce the old
    main-queue backlog or launch-generation implementation.
  - **Raw-output observers use stable callback references.** Direct-delivery parsing invokes the
    host's byte observer on the SwiftTerm reader thread, after parsing and before the borrowed PTY
    buffer can be reused. The observer is held by `LockedBytesCallback`, which snapshots a stable
    callback object under its lock and invokes it after unlocking; it is never returned as a raw
    function through generic `Locked<Value>.withLock`. Under Swift 6.2, repeatedly
    reading a function through that generic inout seam can layer reabstraction thunks until the
    reader stack overflows. A nil observer performs no byte copy, while an installed observer gets
    an independently owned array that it may hand to another queue.
  - **A terminal bell crosses the parser-to-main event queue before host work.** The parser calls
    `TerminalDelegate.bell(source: Terminal)` while it owns `TerminalLock`; `TerminalView` turns
    that into a coalesced `.bell` event, applies the style/rate policy on main, and only then calls
    `TerminalViewDelegate.bell(source: TerminalView)`. `LocalProcessTerminalView` implements that
    second requirement as an open method so `EmojiFixedTerminalView` can replace the default beep
    without intercepting the lock-held parser callback. This ordering is a deadlock boundary, not
    only a UI-thread convenience: a synchronous host activity notification can wait for main while
    main is reading terminal text and waiting for the same lock. `TerminalBellTests` blocks main
    until a background BEL feed returns, then proves both the callback and its main-queue observer
    still arrive.
  - **Mouse-wheel coordinates are viewport-relative.** Full-screen clients such as Claude enable
    mouse reporting and receive ordinary wheel input themselves; Option-wheel is the explicit
    local-scrollback escape hatch. Holding history above the live edge sets
    `Terminal.userScrolling`, so output repaints do not pull the viewport back to the bottom.
  - **An inline transcript has a content-shaped live end.** The normal terminal answer keeps the
    complete live grid at the bottom of scrollback, including every unused row below the cursor.
    That is required for shells and cursor-addressed/full-screen programs, but Codex's supported
    `--no-alt-screen` viewport uses only a compact run of rows and left a trackpad flick resting on
    a mostly empty page. `TerminalView.scrollbackEnd = .lastPopulatedRow` clamps only that host-
    declared inline viewport to its last populated-or-cursor row, scans only the visible grid,
    follows growth while the user is at the live edge, and leaves every other terminal on
    `.screen`. Threading grants the mode through the provider capability that also documents the
    inline launch contract; see [`sessions.md`](sessions.md).
  - **Wheel reports are rate-limited, and dropped rather than queued.** A pty carries no message
    boundaries and its input queue fills a byte at a time, so a client that is mid-render when
    reports arrive resumes reading *inside* one; a stdin parser that does not carry a partial
    escape sequence across reads then drops the orphaned `ESC [ <` and takes the rest for typing.
    `65;104;33M` appearing in Claude Code's composer while scrolling is this, and only this. The
    bytes themselves arrive in order — measured, `LocalProcess`'s per-write `DispatchIO.write`
    calls do not reorder — and writing a burst as one write instead of thirty made the splitting
    *worse*, so the rate is the whole fix. Against a reader on a 40 ms frame: 100 reports a
    second survived an 800 ms stall with every read still landing on a report boundary; 180 a
    second split one at 800 ms; 300 a second needed only 400 ms. The Mac wheel route and iOS
    `forwardWheelDrag` spend a shared token-bucket policy of 100 a second with a burst of 6, and
    one classic notch now reports once
    instead of being multiplied by the scrollback velocity curve — which was worth up to a
    screenful of reports for a single event, and cleared 1000 a second on any momentum flick.
    A dropped report is right where a queued one is not: a scroll the client never saw is a
    scroll that did not happen, and the next gesture already says where the user wants to be.
    `WheelReportBudgetTests` pins the counts and every program-owned route. The Mac
    `scrollWheel(with:)` override remains open so `EmojiFixedTerminalView` can enforce the host's
    local-input lease around that routing without replacing it. `WheelReportBudget` and iOS
    `forwardWheelDrag` remain public embedding seams so the host can exercise the exact route and
    budget it ships rather than duplicating either policy in its integration tests.
  - **The phone scrolls by the same two rules, and neither one held.** iOS draws the whole buffer
    inside a `UIScrollView` rather than a viewport over `yDisp`, and `updateScroller` pinned
    `contentOffset` to the bottom on every emulator scroll — with no `userScrolling` guard, which
    the Mac has had all along. A mirrored agent writes constantly, so each line of output undid
    the drag: scrolling back through a working session from the phone was not slow, it was
    impossible. `updateScroller` now follows `buffer.yDisp`, `layoutSubviews` mirrors an offset
    the view did not set back into the emulator (`yDisp` plus `Terminal.userScrolling`), a drag in
    flight is left alone and only nudged by the lines the scrollback trimmed under it, and typing
    rejoins the tail. A non-shrinking buffer update preserves UIKit's finger/momentum offset too;
    assigning `contentSize` otherwise clamps a bottom rubber-band synchronously and makes live
    output cancel the system bounce. Accepting that external offset also marks SwiftTerm's frame
    driver dirty:
    changing `yDisp` without refreshing the render snapshot leaves valid buffer rows behind an
    empty `UIScrollView` backing region until unrelated output happens to repaint it. The second
    rule is the wheel: a program that tracks the mouse scrolls its
    *own* content, so one finger is now reported as wheel buttons 4/5 through the shared
    `WheelReportBudget` — the same measured 100/s with a burst of 6 the Mac spends — instead of
    the press-and-drag it used to send, which is a selection gesture and moved nothing at all.
    Both pans live on the one scroll view and two of them cannot both recognise, so mouse
    tracking gives one finger to the program and keeps two for the local scrollback, which is
    this device's option-wheel. Xterm Alternate Scroll Mode remains cursor-key translation, not a
    promise that every TUI uses those keys for history; Codex uses them for composer history and
    is therefore launched in its supported inline mode so the terminal owns its transcript
    scrollback. `isAtScrollbackEnd` exposes the same partial-row/inset boundary that re-engages
    follow mode, and `programOwnsPrimaryScrollGesture` exposes the same mouse/alternate-buffer
    decision that assigns one finger. These are constant-time embedding facts for Threading's
    floating return-to-end control; the host does not infer emulator state from UIKit geometry.
    `RemoteTerminalScrollTests` covers the emulator and affordance rules;
    `AgentLaunchQuotingTests` holds the Codex launch boundary.
  - **`pasteText` is ours.** Upstream reaches bracketed paste only through `paste(_:)`, which
    reads `NSPasteboard.general` — so text that never came from the clipboard could only be sent
    as typing, or by writing over the user's clipboard first. A drop is a paste, and the markers
    are what say so: Claude Code turns a *pasted* image path into `[Image #1]` and Codex into its
    own attachment, while the identical bytes typed stay a line of path. See
    `TerminalDrop` and `TerminalDropPasteTests`, which pin the wire format.
  - **Logical recent-buffer extraction is ours.** `getBufferAsData` is a screen-shaped export:
    every physical grid row ends in a newline, including a row the terminal wrapped only because
    the window was narrow. `getRecentLogicalBufferText(maximumUTF8Bytes:)` instead joins rows
    carrying `BufferLine.isWrapped`, preserves hard line breaks, and walks backwards under its
    byte budget before materialising text. It returns complete logical lines only, so a cap or a
    scrollback trim cannot turn the tail of a path into an apparently complete relative path.
    Threading's attachment detector uses this seam; agent TUIs that pre-wrap their own painted
    rows are covered separately by the provider transcript at the turn boundary.
    The `sinceAbsoluteRow` overload is the bounded polling form: its cursor survives scrollback
    trimming, skips stable rows above the current screen, and always rereads the screen because a
    full-screen TUI can repaint those rows in place without producing a new one. A cursor beyond a
    reset or replacement buffer falls back to the whole retained window. Returning a byte-bounded
    suffix without this read cursor is not bounded work—mostly blank or short scrollback rows can
    still all be translated before the byte budget is spent.
  - **The selection seam is ours**, and it carries copy-on-select. `selectionGestureEnded()` is
    called when a *pointer* gesture settles a selection — a drag released, a double- or
    triple-click, a shift-click extension — and `selectedText` answers what is selected, nil when
    that is nothing. `SelectionService` is internal upstream, so an embedder could see neither.
    Deliberately **not** `selectionChanged(source:)`: that one is posted from every `dragExtend`,
    i.e. every mouse-moved event inside a drag, so a host copying there would rewrite the
    pasteboard dozens of times per gesture and hand back a half-made selection each time. Nothing
    calls it for `selectAll` or for a click whose only effect is to clear a selection. The policy
    lives in the app — `EmojiFixedTerminalView` reads `AppSettings.copiesTerminalSelection` at the
    moment of the gesture, so a toggle needs no notification to reach open terminals.
    Two smaller changes hang off it: `copy(_:)` now refuses an empty selection, because it clears
    the pasteboard *before* writing and so used to throw the user's clipboard away whenever
    something called it with nothing selected (⌘C never did — menu validation gates it — but the
    app's own terminal context menu did, and copy-on-select would have done it on every stray
    click); and `pasteboard` replaces the hardcoded `NSPasteboard.general` in `copy`/`paste` so a
    hosted test can exercise copying without spending the developer's real clipboard, which is
    the same trap as a test writing to `UserDefaults.standard`. `TerminalCopyOnSelectTests` pins
    all of it, including that a one-event drag selects nothing: the selection anchors at the
    first *drag* event, not at the press.
    Selection survival across ordinary output is now upstream, as described above; the
    downstream seam here is exposing the settled pointer gesture and selected text so the host
    can implement copy-on-select without observing every drag update.
  - **The Option-word keys are ours.** `TerminalSession` sets `optionAsMetaKey = false` so
    Option still composes `~ | \ @` on non-US layouts. Upstream's meta branch is also the only
    place that turned Option-arrow into word motion, so that one switch silently dropped the
    whole family: AppKit resolves them to `moveWordLeft:`, `moveWordRight:` and
    `deleteWordBackward:`, which `doCommand(by:)` did not claim, and the entire keypress was
    lost — not a sequence the agent misread, nothing on the PTY at all. Those selectors now send
    `ESC b` / `ESC f` / `ESC DEL`: readline's `backward-word`, `forward-word` and
    `backward-kill-word`, bound by default in both zsh and bash, and all three honoured by
    Claude Code (measured by driving its TUI through a pty — the delete needed a forced repaint
    to read back, since it only writes the delta otherwise). Control-arrow keeps its own branch
    in `keyDown` and its xterm `CSI 1;5D`/`CSI 1;5C` form. `TerminalOptionWordKeyTests` pins each
    sequence, the unmodified keys beside them, and the composition the switch exists to protect.
  - **Colour queries and scheme reporting are upstream.** `OSC 10/11/12` apply their offset to
    the colour slot and answer a query with the code that was requested, so Claude Code's
    `"theme": "auto"` can discover a light terminal instead of falling back to dark-palette ink.
    Upstream also owns `DECSET`/`DECRQM 2031`, `TerminalColorScheme`, `updateColorScheme` and
    `notifyColorScheme`; a subscribed application receives `CSI ? 997 ; 1|2 n` and re-queries
    the palette after a live theme change. Threading supplies the palette and timing, but the
    terminal protocol implementation is no longer a fork delta. See [`themes.md`](themes.md) for
    the whole three-leg contract.
  - **A separate colour for bold default-foreground text is ours.**
    `TerminalView.nativeBoldForegroundColor` is what `mapColor` returns for `.defaultColor` when
    the run is a foreground and carries SGR 1; nil, its default, keeps upstream's behaviour of
    drawing it in `nativeForegroundColor` with a bold face only. Nothing else moves: bold text
    that names an ANSI colour keeps the 0-7 to 8-15 bright shift, and the inverted and truecolor
    paths are untouched. Setting it clears the attribute caches, which key on the style flags and
    so hold one resolved answer per bold state. This exists because an agent writes its headings
    as bold in the terminal's *default* colour, and a palette whose foreground is already its
    brightest tone then had no way to tell a heading from a paragraph; see
    [`themes.md`](themes.md). `resolvedForegroundColor(for:)` is ours too, a read-only seam that
    answers with the colour the renderer's own cached path produced.
  - **Final text-colour observation is ours.** `TerminalView.onLowContrastText` inspects the
    colours after inverse, bold-as-bright, faint alpha, palette lookup and background harmony
    have all resolved, while SwiftTerm is already grouping a visible row for drawing. It never
    changes output. Only meaningful visible runs with an explicit foreground qualify; default
    foreground, whitespace/ornament and SGR concealment do not. The evaluated and reported
    pair sets are independently capped because a process controls 24-bit colour cardinality.
    `TerminalSession` defers the callback out of the draw pass and turns it into the app's
    dismissible diagnostic; see [`themes.md`](themes.md).
  - **Emoji presentation follows the terminal grid, not CoreText's fallback taste.** A simple
    emoji-capable grapheme stored in a one-column cell is rendered with Unicode text presentation
    (VS15), preventing Apple Color Emoji from painting a glossy two-column bitmap over the next
    cell. Two-column emoji, joined sequences, modifiers and keycaps remain untouched. This is a
    render-only transform: the buffer still owns the exact bytes for copy and extraction, and the
    attributed line maps cell boundaries to UTF-16 offsets so selection remains aligned after the
    invisible selector is added. `SwiftTermUnicode` pins the presentation, buffer and selection
    sides; the iPhone Claude TUI fixture carries the real U+23FA marker as rendered evidence.
  - **Still unclaimed, and dead the same way:** `deleteToBeginningOfLine:` (Cmd-Delete). Option
    with *forward* delete never reaches `doCommand(by:)` at all — `NSDeleteFunctionKey` carries
    `.function`, so `keyDown`'s function branch answers it first and sends plain forward-delete,
    dropping the modifier. Fixing that one means touching that branch, not this switch.

- **ThinkingOrbs** (local fork): the dotted "working" thought-orb drawn beside the
  conversation status while a turn is in flight — on the Mac, and in the iPhone chat's
  navigation title.
  - Location: `./Packages/Vendor/ThinkingOrbs/` (git submodule), referenced as a local Swift package through
    `XCLocalSwiftPackageReference` and mirrored entries in `project.pbxproj`. Both app targets
    link it.
  - Upstream: https://github.com/everlof/thinking-orbs-swift — **our fork**, mod it directly.
  - The app uses only the two native front ends: the AppKit `ThinkingOrbView` (a plain `NSView`
    drawing through a CoreGraphics engine, display link on 14+ / 60Hz timer on 13) and the
    UIKit one. SwiftUI ships in the package but neither app touches it, so each stays in its
    own framework.
  - Drawing functions are `@Sendable` values over caller-owned contexts. Polygon paths capture
    finished length tables by value; the global drawing catalogue owns no mutable animation
    state. On Swift 6.2+, each native view's isolated deinitializer releases its display link on
    the main actor, including when the last reference is dropped elsewhere.
  - **The UIKit front end is ours.** Upstream ships SwiftUI and AppKit; `ThinkingOrbUIView.swift`
    adds the same class over the same engine for UIKit, behind
    `#if canImport(UIKit) && !canImport(AppKit)`. Two things differ from a transliteration. It
    flips the CTM before handing the context over, because the engine's geometry is written for
    an unflipped `NSView` and a mode with an up/down reading — the globe's scan meridian, the
    wave — would otherwise run mirrored against the same orb on the Mac. And where AppKit stops
    the display link on window occlusion and enclosing clip views, UIKit stops it on
    `didMoveToWindow`, hidden/transparent ancestors, a bounds/window intersection, and
    background/foreground notifications (tracked from the notifications rather than read from
    `UIApplication.shared`, which app extensions cannot touch).
  - **`staticFrameTime` is ours too**, and it is not `paused`. Pausing freezes whichever frame
    was current, which is a different picture on every launch; a screenshot fixture needs the
    same one every run, so this pins the clock position and stops the link. Reduce Motion takes
    the same path at 0.6. `MobileWorkingOrbView` sets it under
    `THREADING_MOBILE_UI_EVIDENCE_ID`, and pins the variant there too — a per-turn random
    animation is the other thing a baseline cannot survive.
  - The fork tracks upstream's nine tuned states at both 64pt and 20pt: working/orbits,
    searching/globe, solving/rubik, listening/wave, connecting/web, weaving/braid,
    composing/ribbon, breathing/ring, and shaping/morph. Threading exposes all nine as fixed
    Motion choices and includes all nine in the no-immediate-repeat Random pool.
  - **The `tint` seam is ours.** The stock engine draws grayscale ink keyed off a `dark: Bool`,
    so it follows macOS light/dark but knows nothing of Threading's accent. `paint` and the
    connecting mode's `paintLines` gained an optional `tint`: when set, depth rides on opacity
    instead of luminance (an ink mark's visibility is `1 - white` on either substrate), so a
    tinted orb reads identically in light and dark, only in the accent's hue. `WorkingOrbView`
    (in `UI/Design/`) is the theme boundary that drives it from `Design.Surface.accent`,
    re-resolved on a live theme switch and an appearance change. `MobileWorkingOrbView` (in
    `Sources/ThreadingMobile/`) is the phone's counterpart and the only place there that names a
    ThinkingOrbs type; it takes the accent from the palette the Mac sent, and takes the orb's
    light/dark substrate from that theme's mode rather than from iOS's appearance, since the two
    can disagree.

- **LabelMorph** (local fork): the single-line label that morphs a name character by
  character when it changes, used for every session, project and checkout name the app shows.
  - Location: `./Packages/Vendor/LabelMorph/` (git submodule), a local Swift package like the other two.
  - Upstream: https://github.com/everlof/LabelMorph — **our fork**, mod it directly.
  - `MorphingTitleLabel` (in `UI/Design/`) is the Mac theme boundary: the package owns glyph
    layout and animation, the wrapper owns the semantic ink, Reduce Motion, clipping,
    accessibility and the user's chosen preset. `MobileMorphingTitleLabel` and its SwiftUI
    bridge `MobileMorphingTitle` are the phone counterpart. The same retained UIKit wrapper is
    used by SwiftUI list/navigation chrome and the native conversation controller, so a chat
    rename cannot animate in one surface and snap in another.
  - **The engine is AppKit and UIKit.** The fork's platform aliases keep its public font, colour
    and view API native on each side. Core Text outlines are y-up while UIKit layers are y-down;
    `GlyphPath` reflects iOS outlines across the glyph baseline. Omitting that conversion leaves
    settled bitmap glyphs correct but turns the in-flight Shape Morph upside down, which a static
    screenshot cannot expose.
  - Effect protocols and their factory are `@MainActor`, matching the label and layer tree that
    invoke them. The shared scramble timer runs on the main run loop. Raster caches remain
    usable from rendering workers: one lock-owning cache object contains all four maps, and
    every lookup, raster insertion and flush holds that lock. The strict generic iOS build
    checks both simulator architectures; a warm single-architecture build can hide this debt.
  - **Tempo is ours.** `MorphPreset.recommendedTiming` is tuned to show an effect off — one
    large title, watched — and the wrapper brings it to the app's own pace before every morph:
    the per-character duration scaled by `Design.Motion.nameMorphTempo`, and the stagger held
    to a *total* cascade (`Design.Motion.nameMorphCascade`) rather than a per-character step.
    The second is the one that mattered. A stagger is multiplied by the name, so at the default
    preset's 45ms a 26-character session title took 1.7s to settle against a one-word project
    name's 0.8 — the same transition reading as slower the more there was to read, and sidebar
    names are sentences. Budgeted, a transition lands near half a second at any length, and a
    name short enough to fit inside the budget still cascades exactly as the preset asked.
    `morphSettleDuration(to:)` resolves the same timing for the name it is asked about, so a
    repeating preview waits for what will actually play rather than for the last morph's length.
  - **Truncation is ours.** The stock label lays a whole line out from the leading edge and
    lets it run past the view, which the wrapper's clip then cuts dead mid-glyph. That is
    fine for a toolbar item sized to its text and wrong for every sidebar row, where names
    are sentences and the pane is the narrow one. `MorphTruncation.tail` keeps the longest
    head that fits and ends it with an ellipsis — found with one `CTLineGetStringIndexForPosition`
    rather than a search, then verified and stepped back by *composed character* so a cut
    never lands inside a surrogate pair. `intrinsicContentSize` still reports the whole
    text's width, so Auto Layout hears what the label wants and truncation only describes
    what it does once given less.
  - **A glyph kept where the eye last saw it moves as a slot, not as a frame.** The morph is
    built in the label's layout pass, against the bounds the new text settles in, and the
    label may have moved in its window since the text changed — a row scrolled into view, a
    title re-centred. So every old glyph is first shifted to stay where it was drawn, and the
    morph travels the difference. That shift goes through `GlyphLayer.shift(by:)`, which moves
    the slot with the frame, because `apply(_:)` decides it has nothing to do by comparing
    slots. Offsetting the frame alone shipped as a sidebar row whose first letter sat a line
    below the rest of its name indefinitely: "Precis contrast" was renamed "PREVIEW" in the
    pass that moved the row, six characters were replaced and rebuilt on the line, and the P
    — same character, same slot — was handed a slot equal to the one it held, kept the shift,
    was asked for no animation, and gave no later pass a reason to touch it. The slot model
    said the P was on the line the whole time; only the layer disagreed, which is why the
    regression tests (`MorphingLabelMoveDuringMorphTests` in the package,
    `SidebarTitleMorphTests` here) assert on the layers.
  - **Assigning the value already in force costs nothing** (`font`, `textColor`,
    `alignment` all guard on equality). Each rebuilds or repaints every glyph layer, and a
    sidebar row restates all three on every configure — which happens continuously while an
    agent works.
  - **The phone list stays proportional to what is visible.** Session rows remain in their
    `LazyVStack`; each visible row retains one wrapper, and an unchanged SwiftUI update is stopped
    by the package's equality guards. The duration and total cascade are bounded independently of
    title length, so neither a long name nor an unbounded session history adds background work.
  - **Glyph rasterisation is ours** (`GlyphRaster`, `GlyphLayer`). The stock label draws each
    character with a `CATextLayer`, which is invisible at 2x and measurably worse at 1x —
    an external monitor at its native resolution, where one point is one pixel. Against
    AppKit's own rasterisation of the same line at 13pt (ink = mean coverage, edge = mean
    absolute horizontal gradient), a `CATextLayer` line measures ink 0.1187 / edge 27.73
    where AppKit measures 0.1397 / 34.21. Two causes, and a trap under each:
    - *Font smoothing does not run in a transparent context.* Smoothing is the
      stem-darkening pass macOS applies below 2x, and a `CATextLayer` owns a transparent
      backing store, so it never gets it. The fix is to draw the glyph against an **opaque**
      ground — but the tiles cannot then be used as they are, because glyphs overlap by
      their side bearings and each opaque tile paints its ground over its neighbour's
      overhang. That version measured 0.0984, *lighter* than the `CATextLayer` it replaced.
      So the smoothed pixels are inverted back into a coverage mask, which keeps the
      dilation and restores transparency. Only the ground's **polarity** matters: coverage
      measures identical against white and any other light colour, and likewise on the dark
      side, which is why `MorphingTitleLabel` states one structural role rather than each
      row's exact fill.
    - *A fractional layer origin is resampled by the compositor.* The tile is snapped to
      whole device pixels and the remainder baked into the raster. The bake size is not a
      free choice: Core Graphics quantises horizontal glyph positions to **thirds** of a
      device pixel, so sweeping a glyph across one pixel yields exactly three distinct
      rasters. Three phases reproduce AppKit exactly; four looks entirely reasonable and
      lands a third of the glyphs in the wrong bucket.
  - **A colour glyph never enters that pipeline.** Every step above assumes the glyph is an
    outline the engine inks in one colour, and the inversion reads a single channel back. Apple
    Color Emoji is artwork the engine composites as authored, so one channel of it is a
    silhouette: 🚀 came out a grey ghost, and ✳ — whose colour form is a green asterisk on a
    shaded plate — came out a white asterisk with a dark cap over its top spoke, which is what
    shipped in the phone's navigation title. `GlyphRaster.isColorGlyph` asks the *resolved run*
    rather than the character, because the fallback cascade is what decides and it differs by
    platform: macOS satisfies U+2733 from Zapf Dingbats and iOS from `.AppleColorEmojiUI`, from
    the same string. Colour tiles are drawn transparent, unsmoothed, untinted, and cached
    without the ink. `GlyphMorphEffect` cross-fades them, because a bitmap glyph has no outline
    for a shape stand-in and concealing the incoming layer would blink the character out.
    Which presentation a *mark* should ask for is the host's call, not the package's — see
    `MobileGlyphPresentation`, which asks for VS15 on emoji-capable symbols whose own default
    presentation is text, so an agent's mark is the same glyph on both screens.
  - **A morph is built against the geometry it starts in, so the host owes it stable bounds.**
    `setText` records the change — the new text, `invalidateIntrinsicContentSize`, where the
    line stood in its window — and asks for a layout pass; `layout()` / `layoutSubviews()` then
    builds the morph, animating every character to a slot computed in the bounds that pass
    settled. It used to resolve that geometry eagerly, with `window?.layoutIfNeeded()` inside
    the setter, and that is the one thing a label must not do: a setter runs wherever the host
    calls it, and `MobileMorphingTitle` and `MobileConnectionStatusLine` call it from
    `updateUIView`, inside SwiftUI's own graph update. Laying the window out there lays the
    hosting view out, which renders the SwiftUI graph while that graph is still updating, and
    AttributeGraph reported the re-entry as a dependency cycle for every attribute it met on the
    way round: 46 `=== AttributeGraph: cycle detected ===` lines on every scene activation and
    25 after every keychain write on a paired phone, unseen because they go to the process's
    `stderr` and nothing reads a device's `stderr`. `MobileConnectionStatusLineView.update` made the same
    shape of call one line later, a `layoutIfNeeded()` on itself to place its mark beside the new
    phrase; scoped to its own subtree it was not seen to re-enter, but it asks for layout now and
    lets the pass place it. Source inspection failed to find this twice;
    what found it was relaunching the installed build with `AG_TRAP_CYCLES=1`
    (`xcrun devicectl device process launch -e '{"AG_TRAP_CYCLES":"1"}' …`), which aborts at
    the first cycle and leaves a symbolicated crash report with the whole chain in it.
    `MobileNavigationTitleMorphTests` reproduces the same report in the simulator and now reads
    the standard streams for it. Deferring costs nothing visible — the layout pass and the animation's first
    frame commit in the same transaction — and the whole-window layout every sidebar rename used
    to force on the Mac went with it. **Nothing reached from `updateUIView` calls
    `layoutIfNeeded`**; a representable's UIKit view sets what it knows and marks itself for
    layout. A host whose layout settles *later* than the label's pass still defeats the morph,
    and SwiftUI is such a host: a `UIViewRepresentable`'s frame is decided in SwiftUI's own
    pass. The morph is then laid out in the old width, the real width lands a frame or two
    later, and `relayoutCurrent()` snaps every glyph to its final slot — on screen, an animation
    that stops half way. This shipped in
    the phone's terminal navigation title, whose principal toolbar item was sized to what it
    said: Claude renaming a chat to `✳ <name>` moved it 27 points mid-morph. `MobileMorphingTitle`
    now fills the width it is offered rather than reporting the width its text wants, and the
    navigation title states an ideal *and* a maximum (`MobileDesign.Size.navigationTitleWidth`)
    rather than measuring one — a stated width alone sat on both buttons of a 320-point bar,
    which hands its title the 176 points its button groups leave. So the settled width depends on
    the device and never on the name. A host that genuinely cannot hold its width still —
    rotation, Dynamic Type — will still see the snap; the package does not yet re-target an
    in-flight morph. The connection phrase under that title was the second host to learn this:
    it hugged its words so a SwiftUI `HStack` could stand the status dot beside it, and a chat
    opening drew "David's MacBook Pro" in two pieces — the head still rising in the old width,
    the tail already lit at its final slot, made by `relayoutCurrent()` when the wider frame
    landed. `MobileConnectionStatusLineView` owns that row now: the label's frame follows from
    the row's width and the mark's slot, and the line measures `textWidth(fitting:)` to stand the
    mark at the drawn phrase itself, so nothing bridged into SwiftUI hugs.
  - **A glyph layer's frame is a raster tile, not the glyph's metrics.** It is padded for
    ink that overhangs the advance and snapped to the pixel grid, so it always overruns the
    text it draws. `CharacterSlot.inkFrame` (exposed as `MorphingLabel.glyphInkFrames`) is
    the box Core Text laid the glyph out in — that is what a caller asking whether a line
    fits, or aligning to its last character, means. Two tests asserted "no glyph runs past
    the label" against the layer frame and started failing on the padding.
  - **Backing-scale changes re-lay out rather than repaint.** A `CATextLayer` re-renders
    itself when `contentsScale` moves, so the old code only had to retag it. A bitmap does
    not, and the slots are scale-dependent besides — they are snapped to a specific pixel
    grid — so dragging a window between a Retina screen and a 1x one rebuilds the line.
  - **Width-only relayout reuses glyphs.** A divider drag used to make every visible title
    rebuild every glyph layer whenever tail truncation crossed one character boundary. The
    unchanged leading prefix now keeps its layers, a changed suffix alone is replaced, and a
    layer whose raster inputs stayed equal moves without invalidating its bitmap. A leading
    line whose displayed text did not change skips Core Text layout entirely; centered and
    trailing lines still respond to width, every alignment still responds to height, and a
    backing-scale change remains a full rebuild. The production sidebar sweep in
    `SidebarTreeBuilderTests` drives 5,000 sessions through 120 width ticks from 220 to 600
    points and back. On the profiling machine this moved resize p95 from 10.9–12.5 ms to
    6.0–6.4 ms, and total resize work from 400–453 ms to 282–300 ms.

- **BorderBeamKit** (local fork): the breathing agent-activity ring over both composers and
  around the sidebar's selected working row, extracted from the author's own verified SwiftUI
  port.
  - Location: `./Packages/Vendor/BorderBeamKit/` (git submodule), a local Swift package like the other two.
  - Upstream: https://github.com/Jakubantalik/border-beam — the `ports/ios/BorderBeamKit`
    tree of the MIT-licensed web library, extracted into a standalone package with a macOS
    demo app (`Demo/run.sh`) replicating the site's playground. **Ours to modify directly.**
    All visual data decodes from the bundled `beam-spec.json` generated from the web source;
    the package's snapshot suite renders the full 40-combination matrix through the real
    SwiftUI + Metal pipeline and fails on any blank frame, which is what pins the pixels —
    app-side tests deliberately assert judgement, not beam pixels.
  - **The AppKit seam is ours** (`BorderBeamHostView`). The rendering is SwiftUI Shader API,
    which the app must never touch (ThinkingOrbs' containment): the package exposes an
    `NSView` that is decorative by contract — `hitTest` answers nil, no accessibility
    elements — and whose `rendersStatically` pins the internal frozen-time environment. That
    pin now also *pauses* the driving `TimelineView` (t and fade are both constants there),
    so the Reduce Motion mode is a genuinely static picture rather than 60 identical frames
    a second. `BorderBeam` preserves an inherited frozen time rather than overriding it with
    nil; otherwise the package's 40-frame Metal matrix captures the hidden pre-appearance fade
    and paints no beam. AppKit's recursive `cacheDisplay` does not preserve a transparent
    `NSHostingView` root: it rasterizes the centre white even though the live compositor is
    correct. `BorderBeamHostView.withCachedDisplayFallback` is therefore the explicit
    offscreen-render contract. It hides only the live shader host for the synchronous draw and
    paints a deterministic spec-derived ring, preserving every surface pixel beneath it. The
    package regression samples the centre after a parent-view cache, and application screenshot
    code reaches the contract only through `AgentActivityBeamView` so the package type remains
    contained at the design-system boundary.
  - **The iOS seam is also theme-owned.** `RemoteTheme.mobileUltraBeam` is the only mobile
    importer and applies the package's tuned pulse to the active Ultra cell; the picker states
    only whether that semantic state is active. `BorderBeam.rendersStatically` exposes the same
    frozen full-opacity frame as the AppKit host so deterministic iOS evidence never samples a
    moving Metal timeline. The live effect still honors Reduce Motion inside the package.
  - **The platform floor is ours.** The Shader APIs need macOS 14 but Threading deploys to
    13, so the package declares `.macOS(.v13)` and every SwiftUI view carries
    `@available(macOS 14.0, *)`. `AgentActivityBeamView` (in `UI/Design/`) is the theme
    boundary that embeds the host behind a runtime availability check — on macOS 13 the
    ring simply does not exist. It also owns the whole visual policy: the count-to-strength
    curve, the adaptive-mono-to-colorful escalation at top ladder effort, and the System-theme-only
    gate (re-read on `AppThemeDidChange`; a styled theme removes the ring outright rather
    than letting the beam's own half-second fade trail the one-pass theme sweep).
  - The `.metal` shader is compiled by Xcode's build system only — a plain `swift build` of
    the package leaves it uncompiled and the beam invisible, which is why the package's
    scripts all go through `xcodebuild`.

- **NativeDiffKit** (remote, ours): the diff *rendering* — line layout, syntax highlighting,
  wrapping, sizing — shared between this app's AppKit views and a UIKit sibling.
  - Location: resolved by SwiftPM (`XCRemoteSwiftPackageReference`), **not** a checkout in
    this tree; editing it means working in its own repository and bumping the pin.
  - Upstream: https://github.com/everlof/NativeDiffKit — ours.
  - `DiffView` (in `UI/Views/`) is the boundary: a thin theme/defaults adapter over
    `NativeDiffAppKit.DiffAppKitView`, re-resolving its palette on theme and backdrop
    changes. Git loading, staging and app theming stay in the app; `GitFileDiff` is a
    typealias for the package's `DiffFile`, and `GitDiffParser.files(fromUnifiedDiff:)`
    delegates to its `UnifiedDiffParser`.
  - **One parser trap worth knowing:** `UnifiedDiffParser` checks `isBinary` before the
    change kind, so a binary add/delete/rename collapses to `.binary` and loses its mode and
    rename lines — which is why Git Review's image rows cannot tell a renamed binary from an
    added one.
  - `ImageCompareView` lives in the app (`UI/Design/`), not the package, for now — hoisting
    it beside the text renderer is the intended move once its modes settle, and its theme
    adapter seam was cut to make that mechanical.

- **InjectionNext** (downloaded developer tool, never a product dependency): opt-in function-body
  hot reloading for the macOS and iOS Simulator Debug apps.
  - `scripts/injection_next.sh` pins release `2.0.1` and its archive SHA-256, then verifies the
    bundle id, version, Developer ID team, code signature and Gatekeeper assessment before caching
    it under the user's Library. Its signed macOS and iOS Simulator clients have
    `/Applications/InjectionNext.app` install names, so the script prepares separate
    ad-hoc-signed cache copies with cache-local install names; neither the tool, package nor
    sources enter this repository, `Package.resolved`, either app bundle or a Release build.
  - `scripts/config/injection-next.xcconfig` exists outside every target configuration. The
    script reaches the supervised Xcode with it through the `OverridingXCConfigPath` user default
    in `com.apple.dt.Xcode`, not through `XCODE_XCCONFIG_FILE`: Swift Build's client fills its
    `environmentConfigPath` from that variable only in `xcodebuild`, and the IDE passes neither
    it nor the launch environment into a build request. Three supervised builds on Xcode 26.5
    carried the variable in Xcode's and `SWBBuildService`'s environment and still linked no
    client, which is how that was found. The IDE's route is the default that `Xcode3Core` reads —
    the same `commandLineConfigPath` an `xcodebuild -xcconfig` flag fills — so the script
    generates a session xcconfig in the tool cache stating both client paths absolutely (the
    IDE does not resolve the environment either) and including the repository config. Because
    `xcodebuild` falls back to the same default, the override is owned for exactly one session:
    installed by `xcode`, refused if another value is already there, and removed by a detached
    waiter when InjectionNext quits or by `stop`; `status` reports it. Normal Xcode,
    command-line builds, hosted tests, profiling, CI and releases therefore retain their
    ordinary linker and compilation-cache behavior. The config also gates itself by Debug,
    wrapper extension and platform: the two app targets load their matching client on macOS and
    iOS Simulator, while Release, physical-device builds, tests and the command-line helpers built
    beside `Threading.app` do not load one or lose their own `OTHER_LDFLAGS`.
  - In that supervised Debug process the config disables Xcode's compilation cache, emits frontend
    commands, links the matching `libmacosxInjection.dylib` or
    `libiphonesimulatorInjection.dylib` with `-interposable`, and supplies platform-specific
    runpaths for the client's XCTest support libraries from the selected Xcode. The script uses
    InjectionNext's supervised-Xcode path rather than its fallback file watcher: command-line
    `xcodebuild` does not create the IDE activity log the fallback needs, and watching the
    repository root makes the upstream app offer to patch `project.pbxproj`. The supervised path
    uses ordinary user state: every Xcode and InjectionNext process must quit before the wrapper
    starts, and every Threading process must quit before Run so the injected Mac app remains the
    sole owner of its live stores. Two project windows in the supervised Xcode keep the Mac and
    Simulator Run sessions alive together.
  - Loading a replacement does not itself make a standing UI ask for another frame. The AppKit
    model-effort matrix invalidates its intrinsic size and display on
    `INJECTION_BUNDLE_NOTIFICATION`; the SwiftUI counterpart increments debug-only state and
    rebuilds its body. Their local numeric metrics are computed accessors rather than initialized
    stored constants, so the measurements themselves remain injectable. This seam is picker-local:
    it does not turn every application injection into a whole-window or whole-scene rebuild.
  - This is an iteration aid, never evidence. It may replace existing function bodies but cannot
    change type layout, stored properties, signatures or the source-file graph. A normal build and
    the relevant tests remain the completion gate, rendered evidence remains the appearance gate,
    and Release remains the performance and shipping gate.


- **Portable proxy helper** (retained source archives, macOS helper plus portable CMake target):
  `Targets/ProxyHost` links libuv 1.53.0, llhttp 9.4.3, Mbed TLS/TF-PSA-Crypto 4.1.1,
  cJSON 1.7.19 and zlib 1.3.2. Their exact pins, origins, unmodified archives and notices live in
  `third_party/manifest.json`; offline provenance tests check them against the build. The Xcode
  phase `scripts/embed_proxy_helper.sh` builds/signs the helper; the bundle carries its notices and
  upstream license texts, and every release publishes its complete source beside the zip
  ([releasing.md](releasing.md#the-proxy-helpers-source)). Legal notices point to that published
  source rather than promising a later offer.
  Our code remains GPL-3.0-only; Mbed TLS uses its Apache-2.0 option. See
  [proxy-engine.md](proxy-engine.md) for the host/C/OS boundaries and memory limits.
