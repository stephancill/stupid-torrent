# Implementation notes — stupid-torrent-client

Running implementation log. Update **before every commit** with a concise entry describing what changed and why. Reference the relevant phase in `docs/planning.md`.

## Unreleased

### 2026-11-28 — New app icon

- New hand-drawn download-arrow artwork for the iOS and tvOS apps. The 1000×1000 source is
  flattened onto white without alpha (App Store icons must be opaque), scaled to 1024×1024 with
  Lanczos, and every size in `Resources/AppIcon.appiconset` and `Assets.xcassets/AppIcon.appiconset`
  is regenerated from that master; `TV/Resources/AppIcon.png` is the 1024 master.

Verification: the icon shows on an iPhone simulator home screen; installed on the Apple TV.

### 2026-11-28 — Fix: Apple TV torrent detail could not scroll or reach Delete

- tvOS only scrolls by moving focus, and the detail screen had nothing focusable above the
  actions: file rows were disabled buttons until playable and the status rows were plain
  `LabeledContent`. With every file unplayable (a partial HEVC season pack) focus stayed on the
  tab bar, so the list could not scroll to Delete. File rows are now always focusable buttons that
  do nothing and render secondary until playable, and the status rows are `.focusable()`.
- The TV library rows have a long-press context menu with Delete Torrent (same confirmation
  alert), so deleting never depends on reaching the detail screen.

Verification: tvOS build green; installed on the Apple TV.

### 2026-11-28 — Per-file selection: adding an episode downloads only that episode (phase 7)

Picking an episode in Search added the whole torrent, so a season pack downloaded every episode.
Per-file selection was in the v1 scope (`planning.md`) but never built.

- Engine: `Torrent(selectedFiles:)` maps the files to a wanted-piece mask
  (`Metainfo.pieces(coveringFiles:)`, boundary pieces included). `PiecePicker` only picks wanted
  pieces sequentially; priority pieces (the streaming window) are still allowed, so playback can
  reach outside the selection. The torrent is complete, stops interest and goes idle once the
  wanted pieces are verified. `TorrentStatus` counts (`verifiedCount`/`pieceCount`) cover the
  selection, and new `selectedBytes`/`verifiedSelectedBytes` drive ETA, the tracker `left` value
  and the iOS continued-download progress. `nil` selection keeps the old whole-torrent behaviour.
- Store: `addMagnet(_:file:)` takes a `TorrentFileChoice` (Torrentio's `fileIdx` and
  `behaviorHints.filename`) and resolves it against the real file list once the metadata
  arrives: the index if its name matches, else the file with that name, else it fails loudly
  ("The torrent doesn't contain …") instead of downloading everything. The selection is saved in
  the torrent's record (`selectedFiles`, optional, so older records decode as "all files") and
  reapplied on restore.
- UI: unselected files sort last, read "Not downloading" instead of their size, and are never
  playable (a finished selection is idle, so a skipped file would never arrive).

Verification: `swift test` 131 green (new: picker wanted mask and priority bypass, selection
completion, an engine-to-engine download that fetches only the selected file's pieces and
completes, file-choice resolution, selection persistence across relaunch). iOS, tvOS and macOS
builds green.

### 2026-11-28 — Show in Files / Finder from the torrent detail menu

- The iOS detail `…` menu has "Show in Files" (iPhone/iPad) or "Show in Finder" (iPhone app on a
  Mac). `TorrentStore.folderURL(for:)` returns the torrent's download folder, creating it if no
  data has been written yet. iOS opens `shareddocuments://<path>`, which the Files app resolves
  because Documents is shared (`UIFileSharingEnabled`, `LSSupportsOpeningDocumentsInPlace`); on a
  Mac it opens the folder's file URL. A failed open shows "Could Not Open Folder" instead of
  doing nothing.

Verification: on an iPhone simulator the menu item opened Files at the torrent's folder (the
very first open on a fresh simulator showed Recents instead, before Files had run once). The Mac
path is built and installed but not yet confirmed by clicking.

### 2026-11-24 — Used and available storage on the Torrents screen

- `TorrentStore.usedStorageBytes()` sums the allocated size of every file under `downloads/` and
  `torrents/` (allocated, so sparse partial downloads count only what is on disk); enumeration
  and resource-value errors throw.
- `TorrentStore.availableStorageBytes()` reads the downloads volume's free space:
  `volumeAvailableCapacityForImportantUsage` on iOS/macOS (includes space the system can purge,
  matching Settings) and `volumeAvailableCapacity` on tvOS, which lacks the important-usage key
  and so can read lower than Settings. It throws when the value is missing.
- `AvailableStorageText` (StupidClientUI) shows "<n> GB used · <n> GB available" as one
  secondary footnote, refreshed every 10 s; either half reads "… unknown" if its query fails. The iOS and tvOS
  library views pin it to the bottom with `safeAreaInset`, so it shows with and without torrents.
  Downloads on tvOS live in Caches, which the system may purge when space runs low.

Verification: iOS, tvOS and macOS builds green; `swift test` green (new: the store reports a
positive value for a real volume, and used storage counts files in downloads and torrents); screenshots on iPhone and Apple TV simulators show the label;
installed on the iPhone and the Apple TV.

### 2026-11-24 — Fix: search field crash when the iPhone app runs on a Mac

- Activating `.searchable` inside the root `TabView` crashed the iPhone app running on an Apple
  Silicon Mac: UIKit's search presentation hides the tab bar (`setSuppressTabBar:`), and the
  resulting layout asks `+[UINavigationBar defaultSizeForOrientation:]` for main-screen bounds,
  which asserts on the Mac (`_screenBasedFocusUnsupported`). Dropping the tab's `.search` role,
  `.tabViewStyle(.tabBarOnly)` and `.toolbar` search placement all still crashed.
- When `ProcessInfo.isiOSAppOnMac`, `TorrentSearchView` uses a plain `TextField` pinned above the
  results instead of `.searchable` (`SearchQueryField`). iPhone and iPad keep the native search
  tab; tvOS keeps `.searchable(text:prompt:)` because it has no `isPresented` variant.
- DEBUG launch arguments `-SearchTab` (open the Search tab) and `-SearchActivate` (activate the
  search field after 1 s, and `fatalError` if it is not presented 2 s later) make the crash
  reproducible without clicking: launch, wait, then check for a crash report.

Verification: with both arguments the Mac app crashed on the old code and every rejected
variant, and stayed up with the field focused (twice) with the text field. iOS, tvOS and macOS
builds green; `swift test` green; on an iPhone simulator the native search tab still activates
with the keyboard up.

### 2026-11-24 — Gapless MKV audio across HLS segments (phase 5)

A real 7.1 E-AC-3 stream (FFmpeg's `7_pt_1.eac3` sample, one 256-sample independent frame plus
one dependent frame per block) muxed into an MKV with ffmpeg played on an iPhone, but audio
chopped every segment. Three causes, all fixed:

- **Audio dropped at every boundary.** ffmpeg (and other muxers) write audio slightly behind
  video, so the cluster that starts with a keyframe also holds the audio for the ~30–70 ms
  before it. `generateSegment` dropped every block before the segment start, and the previous
  segment ends where that cluster begins, so that audio was lost (64 ms at the 10 s boundary of
  `eac3-long.mkv`, 27 ms every 2 s in the test file). Audio blocks up to 100 ms before the
  segment start are now kept; video before the keyframe is still dropped.
- **Decoder reset at every segment.** Each segment had its own local timeline (`tfdt` 0) behind
  an `EXT-X-DISCONTINUITY`, so AVFoundation restarted the audio decoder every segment, which is
  audible with overlapped-transform codecs. Segments now carry global decode times (video `tfdt`
  = cue time) and the playlist has no discontinuities. This reverses the local-timeline decision
  from the replacement-item era; `planning.md` and `mkv-avplayer-transmuxer.md` are updated.
  Segments are still generated independently from the cue index.
- **Jittered sample durations.** Durations came from Matroska timestamp deltas, which are rounded
  to 1 ms: 5.33 ms Dolby frames became 240 or 288 samples. AC-3/E-AC-3 durations now come from
  the bitstream (`DolbyAudioConfig.sampleCount`: 1536 for AC-3, `numblkscod` × 256 per
  independent substream-0 frame for E-AC-3), like AAC's fixed 1024. Audio has no composition
  offset, and each segment's first audio decode time is snapped to the codec frame grid so
  independently generated segments join sample-exactly.

Verification: `swift test` 122 tests green (new: all audio frames of `eac3-long.mkv` survive
segmentation, which fails on the old code; Dolby sample counts; the timeline tests now assert no
discontinuities and global `tfdt`). A dump of the generated HLS for the 7.1 test file showed all
17,718 audio frames in 48 segments with zero audio gaps or overlaps. On an iPhone over a LAN
seeder, the 7.1 file plays through and the periodic chop is much reduced (listened to on the
phone; a 7.1 receiver was not available, so the 8-channel layout itself is not confirmed by ear).

### 2026-11-24 — Playback errors, faster Dolby startup, 7.1 E-AC-3

- Both apps now call `TorrentStreamSession.preparePlayer()` through the shared
  `TorrentPlayerView`, which shows "Can't Play This File" with the reason when preparation
  throws (cancellation and stop are silent). `makePlayer()`, which logged the error and handed
  back an empty `AVPlayer`, is gone. `MKVHLSStreamError`, `MatroskaError` and `TransmuxError`
  carry user-facing `errorDescription`s.
- Dolby (E-AC-3/AC-3) tracks without CodecPrivate no longer wait for the whole first HLS segment:
  the first syncframe is looked up in growing windows (256 KiB, doubling) over complete leading
  clusters (`MatroskaParser.completeLeadingClusters`), falling back to the full segment. This
  matters most when resuming deep into a partial file, where segment 0 is otherwise not needed.
- `dec3` now describes E-AC-3 dependent substreams (7.1 and similar): `num_dep_sub` and
  `chan_loc` come from the dependent frames that follow the independent frame in the same
  block, using ffmpeg's `movenc.c` chanmap→chan_loc mapping (chanmap bits 10…3 → chan_loc bits
  0–7, chanmap bit 1 / LFE2 → bit 8; a dependent frame without a chanmap contributes its
  acmod). Verified with synthetic syncframes only: ffmpeg cannot encode 7.1 E-AC-3, so no real
  7.1 fixture exists.
- New fixture `Fixtures/mkv/eac3-long.mkv` (20 s, H.264 + E-AC-3 5.1, 1 s clusters, 10 s GOP)
  backs a test that preparation reads at most 256 KiB of segment 0 and a test that the file
  plays through `AVPlayer` over HLS with an audio track.
- Kept on purpose: `OrientationLock.playerPresented = false` runs from both the cover's
  `onDismiss` and the player's `onDisappear`. The earlier call happens while the player view
  controller still claims landscape and is often rejected; the later one is effectively the
  retry that makes the device-verified portrait restore (2026-08-30) stick.

Verification: `swift test` 120 tests green; iOS and tvOS `stupid-app build` green; iOS
simulator streams the Big Buck Bunny MP4 mid-download through `preparePlayer()`.

### 2026-11-24 — Docs and state naming after the audit refactors

- `TorrentStatus.State.seeding` is now `.complete`: completed torrents go idle by design
  (they seed only while running a download), so "seeding" misdescribed them. The tvOS label
  reads "Complete".
- `docs/planning.md` and `AGENTS.md` describe the real transport (BSD sockets + `BlockingIO`,
  not `NWConnection`), the current package layout (tvOS, `StupidClientCore`, `StupidClientUI`,
  `TV/`), the new engine modules (`PeerConnector`, `BlockScheduler`, `PeerPool`), what the
  hermetic test support actually provides, and the current `torrent-cli` commands.
- Removed the resolved µTP handover doc, a duplicated notes entry and a second `## Unreleased`
  header. `.gitignore` again ignores the local `/xtool` and `.release/` directories (the latter
  holds release signing material).

### 2026-11-24 — Refactor: engine orchestration

Audit-driven cleanup of `Torrent` and the peer/metadata paths, with five bug fixes.

- **Fix: banning bad peers did nothing.** `outstanding` and `blockSenders` were the same
  map, cleared before verification, and bans stored per-connection UUIDs, so a banned
  address simply reconnected. `BlockScheduler` now records each active piece's contributors
  by `PeerAddress` when a new block is accepted; a failed hash strikes those addresses and
  `PeerPool` bans an address on its second strike (dials, reconnects and inbound accepts
  all check it). Per-block requesters are a `Set<UUID>`, so redundancy counts no longer
  drift when several peers request the same block.
- **Fix: we never seeded.** A session now sends our bitfield after the handshake, `have` to
  every connected peer when a piece verifies, unchokes interested peers (up to 8, refilled
  when an unchoked peer leaves) and serves requests for verified pieces (blocks up to
  128 KiB). Completed torrents still go fully idle (2026-08-08 decision), so seeding
  happens while a torrent is downloading. The `.seeding` state name for an idle complete
  torrent is unchanged because the tvOS views switch over it.
- **Fix: `addPeer` before `run()` dialed immediately**, bypassing the startup gate,
  `storage.prepare()` and the resume-state load. Peers are only queued until the network
  starts; this removes `ensureUTPTransport`, the retired µTP transports and the nil branch
  in µTP connect.
- **Fix: teardown.** `run()`, `pause()` and `stop()` share `teardownNetwork(announcing:)`,
  which closes the listener and µTP transport and announces only when the network had
  started (`stop()` used to announce `.stopped` unconditionally; the end of `run()` leaked
  the listener). The accept loop runs on `BlockingIO.spawn`. `stop()` no longer writes an
  empty sidecar over a torrent that never loaded its resume state.
- **Fix: tracker `left` once complete** went negative with a short last piece; it now uses
  `Metainfo.verifiedByteCount(pieceCount:)`, as does the `stopAfterBytes` check. Also fixed
  the `?? 0 + 1` precedence bug in the verify-failure log.
- `BlockScheduler` (struct, no awaits) owns the picker, `[Int: ActivePiece]` (received
  offsets, byte coverage, cursor, last progress, contributors), requesters, per-peer
  in-flight sets, stall requeue and redundancy caps. The cursor skips received offsets, so
  rewinding it after a disconnect no longer re-requests blocks we have. Stalls clear
  requesters but keep the stalled peer's in-flight set, so it is not asked again for the
  same block. `PeerPool` (struct) owns the dial queue, backoff, strikes and bans.
- `PeerSession` is a `Sendable` struct that only does I/O: it registers with the torrent,
  drains an `AsyncStream` outbox (so bitfield, `have` and requests keep their order) and
  forwards each decoded message to `Torrent.handle(_:from:)`. Peer state (choke/interest,
  bitfield, last message time) lives in the actor as `PeerLink`, which removes the
  `@unchecked Sendable` data race. Requests are scheduled synchronously in the actor
  instead of one actor hop per block. Unknown message ids are ignored rather than dropping
  the peer; frames over 4 MiB are rejected. The 30 s idle timeout is checked by the 1 s
  ticker against `lastReceived` instead of a task group per read.
- `PeerConnector` is the single connect ladder for downloads and magnet metadata: race
  µTP and encrypted TCP, keep the first completed BitTorrent handshake and close the
  other, and retry plaintext TCP only when TCP connected but the encrypted handshake
  failed. Handshakes are bounded by `withTimeout` (TCP handshakes had no limit before),
  and the duplicate connect-timeout race is gone. `MetadataFetcher` is a struct that runs
  the BEP 9/10 exchange over a `PeerConnection`; the bootstrap sweep is 48 workers pulling
  from a peer accumulator that suspends instead of polling.
- `run()` parks on a wake signal (pause, resume, stop, cancellation, a finished download,
  a streaming invalidation) instead of 250/500 ms sleeps, and loops again if a piece is
  invalidated during teardown; `ensureStreamingRepair`'s 600×250 ms spin is gone.
- `Storage` no longer keeps a verified bitfield: `loadVerified(directory:metainfo:)` and
  `saveVerified(_:)` with one static `sidecarURL`. `Torrent.initialStatus` (nonisolated)
  replaces the separate sidecar reads in `TorrentStore` and the duplicated status in
  `TorrentItem` (which used `displayName` while the engine used `name`; both use
  `displayName` now). `verify(piece:)` throws on a short read, and `PieceVerifier` uses it.
- `Metainfo.totalLength`/`fileOffsets` are stored and `length(ofPiece:)` is the one piece
  length helper. `Bitfield` caches its set count. Only ENOSPC maps to
  `StorageError.diskFull`. `Bencode.rawValue(forKey:)` uses the validating parser.
- Removed unused knobs and API: `Torrent.init` `peerID`/`maxActivePeers`,
  `Handshake.make` flags and `supportsDHT`, `PiecePicker` `pieceCount`/`requested`
  parameters, `MetadataFetcher.clientPort`, `MagnetBootstrapper.metainfo(from:)`,
  `MagnetLink.exactSources`, `BValue.dictionaryValue`, `BencodeError.notAString`. Private
  torrents skip the DHT.
- The magnet bootstrap no longer announces itself to the DHT (nothing listens). Tracker
  announces still send port 6881: a live tracker rejected port 0 with "Port can't be 0".
- `TorrentLog` writes through `NSLog` only; the extra stderr write printed every CLI line
  twice.

Tests: `BlockSchedulerTests` (redundancy cap and urgent cap, failure attribution, failure
limit, stall requeue, urgent stall, disconnect release, completion), `PeerPoolTests`
(ban, capacity and backoff), a hermetic `SeedingTests` case where one engine with two
verified pieces serves them to a second engine over loopback, and a Bencode case for
validation inside `rawValue`.

### 2026-11-24 — Refactor: streaming

HLS is now the only Matroska pipeline, and the dead resource-loader transmux paths are gone.

- **Complete files without usable Cues play through HLS.** When the Cues are missing or invalid
  and the file is fully verified, `MKVHLSStream` walks the cluster headers (a 16 KiB probe per
  cluster, grown only when the first primary-track block is further in) and starts a segment at
  each cluster whose first primary-track block is a keyframe. Duration comes from Info, or from
  the last cluster's final frame when Info has none. Segments stay capped at 32 MiB. Partial files
  still need Cues.
- **Fail loudly.** `TorrentStreamSession.preparePlayer()` throws when a file cannot play (for
  example a partial MKV without Cues). `makePlayer()` keeps its non-throwing signature for the
  apps, logs the error and returns an empty `AVPlayer`; the apps should move to `preparePlayer()`
  and show the error.
- **Deleted:** `TransmuxStreamSource` (sequential and precomputed sidx modes),
  `TorrentSeekingPlayer`/`LockedSeekTime`/`PreparedTorrentSeek`, `DeclaredDurationPlayerItem`,
  `makePlayerItem`, the sidx writer and cluster-layout sizing, `reachesEOF` and
  `finishesAllToEndAtFrontier`, `Streaming.version`, and the superseded VLCKit/handover docs.
  The resource loader serves raw bytes for Apple containers only and no longer logs every chunk.
- **Fix: E-AC-3 and AC-3 audio never decoded.** Every audio track was written as `mp4a`, and
  Matroska Dolby tracks carry no CodecPrivate, so there was no `dec3`/`dac3` either. AVAssetReader
  reported `Cannot Decode` for both fixtures. Sample entries are now `ec-3`+`dec3`, `ac-3`+`dac3`
  and `alac`+`alac` (ETSI TS 102 366 Annex F, ISO/IEC 14496-12), with channel count 2 and sample
  size 16 for Dolby entries. The config boxes come from CodecPrivate or, when it is absent, from
  the first audio frame of the first segment (read once during preparation). The syncframe parsers
  also had bugs: E-AC-3 skipped `numblkscod` (misreading acmod/lfeon/bsid at 48 kHz) and assumed
  6 blocks per frame for the data rate; AC-3 read `lfeon` without skipping cmixlev/surmixlev/dsurmod
  and wrote `frmsizecod` instead of `frmsizecod >> 1` as `bit_rate_code`. `bsmod` stays 0 for
  E-AC-3 (ffmpeg does the same; parsing it needs the full mixing-metadata walk), and dependent
  substreams (7.1) are not described in `dec3`. New test: both fixtures decode to LPCM with the
  right channel count.
- **Parser hardening.** One `EBML.forEachChild(in:range:)` replaces about ten copied element loops
  and rejects children that overrun their parent. Integer reads check bounds and length (at most 8
  bytes), and the 8-byte undefined-size marker is now `2^56 - 1`. Undefined-size clusters are
  measured by walking child sizes until a level-1 ID, in one `MatroskaParser.clusterEnd` (the old
  byte-by-byte scan could match inside block payloads, and it treated Void as level-1, so a Void
  inside a cluster ended it). Malformed lacing throws instead of falling back to one frame. An
  uppercase track language no longer traps the `mdhd` writer.
- `MKVRemuxer` is a struct with `mutating consume`; per-segment remuxers come from
  `starting(atTimelineTicks:)` on the prepared one. `TorrentStreamSession` is a `@MainActor`
  class. `MKVHLSStream.mediaSegment` shares one in-flight task per segment id (cancelled when its
  last waiter goes away) and keeps the last segment, instead of a 50 ms poll mutex and an LRU.
  A stream prepared by `isPlaybackAvailable` is cached by info hash and file index, so the session
  reuses it instead of loading the head and Cues again. `HLSLoopbackServer` accepts on a dedicated
  thread via `BlockingIO.spawn` and does blocking socket I/O through `BlockingIO.run`.
- Matroska, MP4 and transmux types are internal; tests use `@testable import`.
- `torrent-cli stream-test`/`stream-play` use `preparePlayer()`, so they test what ships.

Verification: `swift build`, `swift build --product torrent-cli` and `swift test` (102 tests:
the 9 transmux-source tests went away; added cue-less complete-file playback through the
session, partial cue-less failure, segment-request dedupe, Dolby decoding, raw resource-loader
playback, and corrupt-size parsing). The tvOS app compiles against the new API
(`swift build --triple arm64-apple-tvos26.0` in `TV/`).

### 2026-11-24 — Refactor: app layer

Audit-driven cleanup of the iOS/tvOS app layer, with one deliberate breaking change to
persisted app state.

- **Breaking: persisted state.** `.torrent` files are stored as `torrents/<infoHashHex>.torrent`.
  `restore()` renames any legacy display-name file to that name (or deletes it when the canonical
  file already exists), so `remove()` is a single `removeItem` and deletion keeps working for
  existing installs. The three UserDefaults dictionaries (`addedDates`, `pausedIDs`,
  `playbackPositions`) are replaced by one JSON `torrentRecords` entry: a `TorrentRecord`
  (added date, paused flag, playback position per file) per info hash. The old keys are not
  migrated, so added dates, paused state and resume positions reset once after updating; the old
  keys are left in defaults untouched (a few bytes, never read).
- **Shared player.** `TorrentPlayerView` (StupidClientUI) replaces the iOS `PlayerView`, the TV
  `TVPlayerView` and the macOS sheet. Resume/save policy lives in the store:
  `resumePosition(torrent:fileIndex:duration:)` clamps to `duration - 5` and ignores the first and
  last 5 s; `recordPlayhead(seconds:duration:torrent:fileIndex:)` applies the same margins. The
  view saves every 5 s while playing and once on dismiss. The TV previously did not clamp and
  awaited the resume seek; the shared view issues the seek without awaiting (iOS behaviour) so the
  player and its spinner appear immediately. The stream session is created in the view's task
  (it used to be rebuilt on every parent render). On iOS/tvOS one `AVPlayerViewController`
  wrapper shows a loading indicator until `timeControlStatus` becomes `.playing` or the item fails,
  observed with KVO instead of a 100 ms polling task. macOS uses `VideoPlayer` and now presents
  from `store.pendingPlayback` like the other platforms.
- **Other iOS/tvOS sharing.** `store.play(item:fileIndex:)` builds every `PlaybackRequest`;
  `store.needsNetwork` + `.keepsScreenAwake(while:)` (StupidClientUI, also tvOS) replace two
  hand-written idle-timer paths and `IdleTimer.swift`; `.errorAlert(_:message:)` replaces five
  hand-written alert bindings; `copyToClipboard` is shared; `startTorrentEngine()` (verbose log
  in DEBUG, log file on tvOS, DHT warm-up) replaces both App initializers; DEBUG launch helpers
  wait with `store.firstItem()`.
- **Model simplification.** `PlaybackKind` is gone: `Torrent.isPlayable(fileNamed:)`.
  `TorrentStatus.State` drops `.metadata` and `.error` (the engine never produced them).
  `TorrentItem.status` is non-optional (Torrent seeds its own status the same way regardless of
  piece count); `canPause` is replaced by a change-guarded `isComplete` flag, which keeps the
  detail menu from re-rendering on every status tick; `metainfo` forwards to `torrent.metainfo`;
  `fileIndicesBySize` is computed once. `isPaused` starts from the persisted record.
- `TorrentStore`: `items`/`resolvingItems`/`restorationComplete` are `private(set)`;
  `item(infoHash:)`/`isResolving(infoHash:)`/`contains(infoHash:)` back both the duplicate check
  and the search rows; `addFile` rejects duplicates synchronously and reports add failures;
  writing the `.torrent` file throws instead of being ignored; `addFileAndWait` is gone (tests call
  the internal `add(metainfo:persist:)`).
- Search: one `Loadable` state + `LoadableContent` view replace three hand-rolled
  loading/error/retry state machines. Removed unused `MediaKind` Codable/CaseIterable and
  `TorrentioStream.subtitle`.
- `ContinuedDownloadManager`: one end-of-task branch, the torrent is stored directly, the rate
  uses `byteRateString`, the bundle-ID fallback is one constant. Formatting: one
  `compactDuration`, `remainingSeconds` uses `metainfo.totalLength`, shared `percentString`.
- CLI: `add`/`verify` share `CommonOptions` (unknown options and bad values now fail loudly),
  the duplicate `Data.hexString` is gone, and the usage lists `dht-node` and `stream-play`.
- Tooling: `OrientationManager.swift` → `OrientationLock.swift`; test target
  `StupidTorrentClientAppTests` → `StupidClientCoreTests` (no Bencode dependency); stale xtool
  comments and `.gitignore` entries removed; `scripts/release.sh` deleted (an xcodebuild-based
  release script superseded by `stupid-app release`); the debug skill uses
  `stupid-app run --simulator` and the `Default` simulator.
- Kept: the iOS player still clears the orientation pin from both the cover's `onDismiss` and the
  player's `onDisappear` (device-verified fix for AVKit's X button; not re-verified here).

Verification: `swift build`, `swift build --product torrent-cli`, `swift test` (108 tests), iOS
`stupid-app build` and tvOS `stupid-app build` green. New tests: info-hash file naming, record persistence across relaunch (added date, paused, resume clamping), legacy rename.

### 2026-11-24 — Fix: escape magnet links built for Copy Magnet

- The detail menu's magnet escaped `dn`/`tr` with `.urlQueryAllowed`, which leaves `&`, `=` and
  `?` unescaped, so names with `&` and tracker URLs with query strings split into bogus
  parameters. `MagnetLink.build(infoHash:displayName:trackers:)` (TorrentCore, next to the
  parser) escapes everything outside RFC 3986 unreserved characters and drops duplicate
  trackers; Copy Magnet and `TorrentioStream.magnetLink()` both use it.
- The parser now applies `+`-as-space before percent-decoding (it reads
  `percentEncodedQueryItems`), so a literal `%2B` survives a round trip instead of becoming a
  space.
- Test: build→parse round trip with a name containing `&`, `+`, `=`, `?`, a tracker with a query
  string, and a duplicate tracker.

### 2026-11-24 — Feat: Apple TV app (`TV/`)

A tvOS app on the same engine, so torrents stream on an Apple TV.

- `TV/` is its own stupid-app project (`TV/stupid-app.yml`, `platform: tvos`, bundle
  `net.stupidtech.stupid-torrent-tv`) whose package depends on the root package by path.
  The root package declares `.tvOS("26.0")` and exports `StupidClientCore` as a library so
  the TV target can use the engine, streaming and store unchanged (all compile for tvOS
  as-is).
- TV UI (`TV/Sources/StupidTorrentTV`): list with an Add row, add sheet (magnet text field
  for the iPhone keyboard, plus a Big Buck Bunny sample), detail with status, files
  (play when streamable), pause/resume and delete, and a full-screen
  `AVPlayerViewController` that resumes and periodically saves the playhead. Idle timer is
  held while downloading.
- `TorrentStore()` uses Caches on tvOS: tvOS has no writable Documents directory. Caches can
  be purged by the system.
- Shared formatting helpers (`magnetLink`, `byteString`, `relativeTime`, ...) moved from the
  iOS views to `StupidClientCore/Formatting.swift`.

Verification: iOS `stupid-app build`, macOS `swift build`, and tvOS `stupid-app build` green;
installed on an Apple TV HD with `stupid-app run --network` (launched from the home
screen; stupid-app cannot launch on tvOS until it mounts the developer disk image).

### 2026-11-24 — Portable engine I/O and urgent streaming for tvOS

Running on an Apple TV HD (2 cores) exposed engine work that only held on phones.

- **Blocking socket work never uses the cooperative pool.** `BlockingIO.run` executes a blocking
  operation on a dedicated `Thread`; `UDPTrackerClient.announce` now goes through it. The µTP
  receive loop previously occupied a pool thread permanently via `Task.detached` (one of only two
  on the TV), starving actors and freezing the engine; `UTPTransport` now reads datagrams on a
  named "utp-receive" thread and hands them, in order, to a task that dispatches into the actor.
- **The stream-blocking piece is urgent.** `Torrent.streamPriority` records the first unverified
  piece of the player's window in `urgentPieces`; it is requested with endgame-style redundancy
  (`maxUrgentRedundancy` 4 instead of 2) and has a 3 s stall timeout instead of 20 s, so a
  trickling peer cannot hold playback hostage.
- `TorrentLog.logToFile(at:)` mirrors the engine log into a 20 MB-capped file so the Apple TV app
  can pull diagnostics from its container, where the unified log is hard to reach.

### 2026-11-24 — Refactor: transport layer cleanup (sockets, PeerStream, MSE, DH, DHT, µTP, trackers)

Audit-driven cleanup of the transport layer, with three bug fixes.

- **Fix: descriptor reuse race.** `TCPSocket`/`UDPSocket`/`TCPListener` share a
  `SocketDescriptor` that counts in-flight syscalls. `close()` marks it closed and, while a
  syscall is running, only calls `shutdown(SHUT_RDWR)`; the last user closes the fd, so it is
  closed exactly once and no syscall can run on a closed or reused descriptor. On Darwin
  `shutdown` wakes blocked TCP `read`/`write` but not `accept` or UDP `recvfrom` (both return
  `ENOTCONN` without waking), so those wait in `poll` slices of 250 ms that re-check the closed
  flag; `TCPSocket.connect` polls the same way. The EBADF workarounds (thread-per-send, the
  comment in `MetadataExchange.fetch`) are gone.
- **Fix: DHT tokens broke node identity.** `KRPCNodeInfo` no longer carries the mutable
  `token` (it was part of the synthesized `Hashable`, so `queried` sets missed re-seen nodes and
  the announce fast path never matched). Tokens live in a per-infohash map filled by `lookup`
  and used by `announce`; equality stays id+host+port because bootstrap routers all share the
  zero id.
- **Fix: DHT peer cache evicted good peers.** The three merge paths are one
  `mergedPeerCache`: good peers first, then newly added peers, then older unconfirmed ones,
  capped at 500. Fresh peers outrank stale ones so new `get_peers`/`announce_peer` results
  survive a full cache.
- `PeerStream`: one `NSCondition` guards the buffer, pending read, outbox and ciphers. A
  per-stream writer thread drains a FIFO outbox; payloads are RC4-encrypted when they are
  enqueued under the lock, so ciphertext order always matches write order. `connect(host:port:)`
  runs through `BlockingIO.run`; accepted streams start I/O in `init(fd:)`. Buffered bytes are
  still delivered after the peer closes.
- `BlockingIO` is public and gains `spawn(name:)` for long-lived loops.
  `UDPSocket.datagrams(name:)` is the single receive loop (an `AsyncStream<Datagram>` fed by
  a dedicated thread, reusing one 64 KiB buffer) for both DHT and µTP. `receive(timeout:)`
  returns a `Datagram` with a `PeerAddress` sender and is used by the UDP tracker.
- `DHTClient` is an actor (binds in `init`, default port 0, receive loop starts at once),
  `RoutingTable` is a struct, and pending transactions are keyed by `Data`. Transaction ids
  stay 4 bytes and re-roll on collision: 2-byte ids collided under sustained load and
  orphaned continuations. Cache files share one `cacheFile(named:)`.
- `PeerAddress` owns IPv4/IPv6 compact peer parsing and encoding (port-0 peers are dropped
  everywhere) and dotted-quad formatting. HTTP and UDP tracker clients are structs. Both throw
  `TrackerError.failureReason`, and `AnnounceResponse.failureReason` is removed.
- Byte-order helpers live only in `Data+ByteOrder` and index from `startIndex`, so they work
  on slices. PeerWire, µTP and KRPC use them.
- `BigUInt` is replaced by a private fixed-width (12×64-bit) Montgomery field in `DH.swift`:
  R² and m' are computed once for the BEP 10 prime, and the exponent is scanned bit by bit
  without shifting. Private keys are `Data`, and outputs are exactly 96 bytes, so no padding
  step is needed.
- `MSEHandshake` is an enum with `initiate`/`respond` that returns the negotiated method. It
  uses local ciphers and a shared key derivation and sync scan, and enables stream encryption
  only for RC4. The responder now enables decryption before putting the decrypted IA back at
  the front of the buffer. Before, decryption was enabled afterwards, so IA bytes were
  decrypted twice.
- µTP: `UTPConnection` conforms to `PeerTransport` itself (`UTPStream` is deleted), and its
  `close()` also unregisters it from the transport. Removed dead states, extensions, the
  extension-bits path, `sendFIN` and `lastAcked`; decoding still skips unknown extensions.
  The receive buffer is one `Data`. `UTPTransport.send` is nonisolated, so connections no
  longer hop through the transport actor for every packet. Accept handlers still run in their
  own task so a long-lived session never blocks demuxing.

Tests: new `TransportTests` (slice-safe byte order, compact peers, tracker failure reason,
listener and datagram loops unblock on close, pending read fails on close, an MSE loopback
handshake with 64 concurrent encrypted sends), DHT lookup→announce and peer-cache merge tests,
and an unknown-extension µTP decode test.

### 2026-08-30 — Fix: player dismiss returns the app to portrait

Follow-up to the always-landscape player: dismissing the player (AVKit's native X) was
leaving the torrent detail stuck in landscape on a real device. Two layers:

- Orientation is now driven purely by `OrientationLock.playerPresented` (removed the global
  `forced` override): `mask()` is `.landscape` during the player and `.portrait` after it.
  `playerPresented` is a `didSet` that calls a `rotate(to:)` helper; the mask is portrait-only
  once the player dismisses, which forces a real device back to portrait.
- Dismissal is ensured from both `PlayerView.onDisappear` and the cover's `onDismiss`, so
  closing via AVKit's X (not just a swipe) always clears the pin. `rotate(to:)` combines the
  sanctioned `UIWindowScene.requestGeometryUpdate` (with one retry, since the initial request
  is often rejected while the player view controller still claims portrait) with the legacy
  `UIDevice`-orientation/`attemptRotationToDeviceOrientation` triggers that in-market apps
  use to force the interface to follow.

Verification: macOS `swift build` and `stupid-app build` green. Confirmed working on a
physical device (TestFlight build 11): dismissing the player from the detail/open state
returns the torrent UI to portrait. The iOS simulator itself does not reverse from landscape
back to portrait once programmatically rotated, so this was validated on-device.

### 2026-08-29 — Fix: landscape only while the player is active (and after closing with X)

Follow-up to the always-landscape player: the landscape pin leaked to the torrent detail.
Root cause was a global `forced` override active whether or not the player is actually up.
The orientation is now driven purely by `OrientationLock.playerPresented`:

- Removed the `forced`/`force()`/`clearForce()`. `OrientationLock.playerPresented` is a
  `didSet` that requests the scene geometry; `mask()` returns `.landscape` while the player
  is presented and `.portrait` otherwise (iPad unchanged, still `.all`).
- `PlayerView.onAppear`/`.onDisappear` just toggle `playerPresented`. `ContentView` also
  added `.fullScreenCover(... onDismiss:)` that clears it, so dismissing via AVKit's native
  X (not just a swipe) always returns the detail to portrait.
- `requestGeometryUpdate` retries once on failure: the portrait request can be rejected while
  AVPlayer is tearing down, which previously left the detail stuck in landscape.

Verification: macOS `swift build` and `stupid-app build` green; on iOS 26.3 simulator the
detail/list stay portrait and the player flips to `landscapeRight`.

### 2026-08-29 — Feat: playback screen is always landscape

The playback (full-screen player) screen is now always presented in landscape, rather than
relying on a manual rotate button. A rotate button was attempted first but fought AVKit's
own transport surface, so it was dropped in favor of unconditional landscape.

- `OrientationLock` gained a `forced` orientation override (`force(_:)` / `clearForce()`).
  When set, `mask()` returns only that orientation before the player-presented/iPad logic.
  Rotation is driven by the modern `UIWindowScene.requestGeometryUpdate(.iOS(...))`
  (iOS 16+), which works with Rotation Lock enabled and on the simulator — the interface
  genuinely rotates to `landscapeRight`.
- `PlayerView.onAppear` forces `.landscapeRight` while the player is up; `onDisappear`
  clears the force (and `playerPresented`), so the torrent list returns to portrait. iPad is
  unaffected (its `mask()` already allows `.all`).
- Note: `AVPlayerViewController.customOverlayViewController` is **tvOS-only**
  (`API_UNAVAILABLE(ios)`), which is why an earlier attempt to sync a button with AVKit's
  native controls was not viable on iOS.

Verification: macOS `swift build` and `stupid-app build` (arm64 iOS) both green; on the iOS
26.3 simulator opening Big Buck Bunny flips the scene to `landscapeRight` (UIKit log) and
displays AVPlayer's native landscape transport, with no custom button overlay remaining.

### 2026-08-29 — Feat: resumable playback via cached timestamps

Opening a media file now resumes from where you last left off. The player caches the
playhead position (seconds) per torrent file and seeks back to it on the next open.

- `TorrentStore` now keeps all three small per-torrent preference maps in `UserDefaults`
  instead of JSON sidecar files in Documents: added dates, paused set, and playback
  positions (keyed by `"<infoHash>|<fileIndex>"`). `playbackPosition(torrent:fileIndex:)` /
  `savePlaybackPosition(...)` are the new public surface; `remove` also clears the torrent's
  cached positions. These are all transient app preferences rather than torrent lifecycle
  data that must ride along with the data directory, so `UserDefaults` is the right home. The
  store seam accepts an injectable `UserDefaults` suite so tests stay hermetic. No data
  migration is needed (preferences are non-critical and simply re-saved on next change).
- `PlayerView` now takes the store, torrent, and file index. On open it seeks to the cached
  position (skipping positions inside the opening window or within 5 s of the end, both of
  which mean "play from the top"); on dismiss it persists the current time (ignoring the
  first 5 s and the last 5 s so finished/never-started media start fresh). A ticker on the
  player view also persists the playhead every 5 s while actively playing, so a force-quit
  or system kill still resumes near the last watched point — not only when the player is
  dismissed. The ticker lives on the view's lifetime (not the transient loading branch) and
  is cancelled with the view's task when the player closes.
- New `playbackPositionPersistsAcrossRelaunch` regression: saving a position, then a fresh
  store over the same defaults, reads it back.

Verification: all 84 tests pass (3 in `TorrentStorePersistenceTests`); `swift build` green.

### 2026-08-27 — Fix: torrent deletion really sticks (delete ALL persisted copies + store tests)

The 2026-08-27 `Metainfo` fix stopped new info-hash drift, but a device retest (Wolf of Wall
Street "deleted, still there after reopen") showed `remove()` could still leave the torrent
behind: it deleted only the FIRST `.torrent` file matching the info hash and `break`-ed. The
same torrent is legitimately persisted under several display-name files (a file import names
it by its internal `name`, a magnet by its `dn`), so any leftover copy made `restore()`
re-add it on every relaunch.

- `TorrentStore.remove` now deletes **every** persisted `.torrent` whose info hash matches
  the item's id (the `break` is gone). This also cleans up legacy duplicate files.
- Split the store layer out of the `@main` app target into a new library target
  `StupidClientCore` (`TorrentStore`, `TorrentItem`, `ContinuedDownloadManager` moved;
  cross-module surface made `public`) so `TorrentStore` can be unit-tested — the app target
  cannot be linked into a test runner (duplicate `_main`). App target now depends on
  `StupidClientCore`; `stupid-app build` still produces the single app product.
- `TorrentStore` gained a documents-URL test seam (`init(documentsURL:dhtEnabled:)`), an
  awaitable `addFileAndWait` file-import seam, and DHT-disable for hermetic tests.
- New `TorrentStorePersistenceTests` (2 tests): a deleted torrent stays deleted across a
  simulated relaunch (fresh store over the same documents dir), and `remove` deletes every
  persisted copy when the same torrent lives under two display-name files.

Verification: the duplicate-copies test fails against the old `break` logic and passes now;
all 83 tests pass; `stupid-app build` green.

### 2026-08-27 — Fix: deletion persists (info hash drift in persisted `.torrent` files)

Deleting a torrent (Wolf of Wall Street report) didn't stick: `Metainfo.torrentData()`
re-encoded the raw `info` dict through the canonical encoder, so any torrent whose embedded
info dict was not already byte-canonical (unsorted keys) was persisted with a *different*
SHA-1 info hash than the in-memory item. `TorrentStore.remove` deletes the persisted
`.torrent` by matching that hash — no match → the file survived → `restore()` re-added the
torrent on the next launch. The same drift also explains the earlier "Succession vanished
after the crash": on relaunch the torrent was restored under a drifted hash/id (fresh data
directory), so the old download looked gone.

- `Metainfo.torrentData()` now emits the `info` value as the original raw `infoDict` bytes
  (announce-list / display-name keys stay canonically encoded), so a persisted `.torrent`
  always re-parses to the identical infohash. `Metainfo` gained a private
  `byteString(_:)` helper.
- New regression `persistedNonCanonicalInfoPreservesInfoHash`: an info dict with unsorted
  keys (name, pieces, length, piece length) must round-trip through `torrentData()` with an
  unchanged info hash. RED before the fix (hash differed), GREEN after. 81 tests pass.
- Note: files already persisted with a drifted hash are deleted normally once the fixed
  build has restored them (restore yields the file's own id → `remove` matches), so no
  migration is needed.

### 2026-08-27 — Feat: dev-build engine logging via the unified log (crash diagnostic aid)

After a device crash mid-stream (Succession) produced no per-app `.ips` and the newest
`JetsamEvent` (2026-08-26 19:38) was classified as a resource-limit termination, verbose
logging was reinstated for Debug builds only, routed through the unified log instead of raw
stderr so a crash is contextualized and the flood that SIGKILL'd build 5 cannot recur.

- `TorrentLog.log` now emits to `NSLog` (unified log) in addition to stderr, capped at
  `maxPerSecond` (200/s) via an NSLock-guarded sliding window so engine hot loops
  (per-refill "requesting N blocks", streaming serve logs) are coalesced rather than
  overwhelming the process. `TorrentLog.verbose` stays default-off.
- App init enables `TorrentLog.verbose = true` only under `#if DEBUG`; TestFlight/Release
  builds remain quiet.
- Verification: `swift build` and all 80 tests pass; `stupid-app run --network`
  (UDID `00008130-001C4CA030A1401C`) built, signed, installed, and launched the Debug
  build (pid 11357).

### 2026-08-20 — Fix: serialize engine startup during restore

TestFlight build 5 still reproduced the launch-time `SIGKILL` after verbose logging was disabled. Isolating the persisted restore set showed that each torrent launched successfully alone, while the initial concurrent restore of three active torrents triggered the failure. Each `Torrent` previously allowed 50 peers and TCP uses dedicated connect, reader, and send threads, so restoring three torrents could create roughly 150 persistent peer threads plus transient connection and send threads at once.

`Torrent.run()` now serializes only resume loading, restored-piece revalidation, and network initialization through a process-wide startup gate. Partial torrents verify restored pieces inside that gate instead of launching overlapping background hash passes. `TorrentStore` restores every row immediately with no timer, and all torrents retain the engine's existing 50-peer limit once startup completes, so the UI has no visible stagger and steady-state throughput is unaffected.

Verification: the startup-gate regression proves a second caller cannot enter until the first releases; all 80 tests pass. The gate-based development build remained alive after 30 seconds on the physical iPhone with all three persisted torrents restored, and launched successfully on the iOS 26.3 simulator. Build 6 was uploaded to TestFlight and reached `READY_FOR_BETA_TESTING`.

### 2026-08-20 — Feat: continue user-started downloads in the background on iOS 26

Replaced the foreground-only product assumption with iOS 26 continued processing. Each active incomplete torrent registers and submits a `BGContinuedProcessingTaskRequest` whose identifier is keyed by the info hash when it is added or resumed. Restored torrents register during restoration, then submit once restoration is complete and the SwiftUI scene is fully active. The task observes the existing `StatusBroadcast`, reports byte-accurate verified progress and download rate through the system UI, completes when every piece verifies, and pauses the torrent so peer sockets close and resume state persists when the task expires or the user cancels it. Pausing or deleting a torrent cancels its request. Download payloads, nested directories, and verified-piece sidecars use `completeUntilFirstUserAuthentication` protection so an active task retains storage access after the phone locks. Background seeding remains disabled.

Raised the iOS deployment target from 17 to 26 and added the `processing` background mode plus the wildcard `BGTaskSchedulerPermittedIdentifiers` entry. Added `Metainfo.verifiedByteCount(pieceCount:)` and regression coverage proving progress clamps negative counts and the short final piece to the exact torrent length.

Verification: all 80 Swift tests pass; `stupid-app build` produces an iOS 26.0 binary with the expected background modes and permitted identifier in the packaged plist; the app was reinstalled and launched on the iOS 26.3 simulator. Simulator returned the documented `BGTaskSchedulerErrorDomain error 1` because it does not support background processing, so final validation used `stupid-app run --network` on a physical iPhone running iOS 26.6. The first physical run exposed a Swift actor-isolation crash because BackgroundTasks invoked the inherited actor-isolated launch closure on its dispatch queue; nonisolated launch/expiration adapters now synchronously install provisional progress and the expiration handler, then hop into `ContinuedDownloadManager`. A second device run found that a pause operation could cancel a newly resumed task after the UI already displayed Paused; cancellation now completes before `Torrent.pause()` publishes that state. Transfer rates also retained the last pre-pause value because the timer-driven sampler did not reliably wake through the physical background transition; pause/resume now reset its baseline, elapsed time is included in the rate calculation, and throttled block receipts provide a once-per-second fallback status sample. With these fixes, an explicit Pause -> Resume produced a persistent system activity, verified torrent progress continued for more than 30 seconds after the Home gesture, and speed updated in both the activity and detail view. Submitting restored tasks directly inside restoration still caused iOS to report `Task Failed` when minimized because the scene had not completed activation; deferring submission until both restoration completion and `scenePhase == .active` fixed that path. The final startup test confirmed a restored torrent created persistent system activity and continued progressing for more than 30 seconds after Home without Pause/Resume; a separate lock test confirmed progress and speed continued through a 30-second phone lock. Build 7 was uploaded to TestFlight and reached `READY_FOR_BETA_TESTING`.

### 2026-08-20 — Fix: disable verbose peer logging in app builds

The app became unresponsive and was killed shortly after launch while restoring active torrents because `TorrentLog.verbose` was enabled unconditionally. Peer pipeline refills synchronously emitted thousands of stderr writes such as `requesting 48 blocks`, overwhelming the process during startup. Removed the app-level verbose override so normal and TestFlight builds use `TorrentLog`'s disabled default; explicit CLI diagnostics can still enable it. Reproduced on an iPhone with the persisted restore set, verified the filtered development build remained responsive with all torrent metadata restored, and uploaded build 5 to TestFlight (`READY_FOR_BETA_TESTING`). All 78 tests pass and the app launches on the iOS simulator.

### 2026-08-16 — Fix: HEVC 10-bit MKVs with laced AAC would not play (spinner forever)

Reproduced "player opens, loading spinner never plays" on a 10-bit x265 WEBRip (Minions & Monsters) in the iOS simulator and via `torrent-cli stream-play`. The HLS server served the init + segments fine and AVPlayer reached `readyToPlay`, but the playhead froze at 0. Bisected with a small HEVC Main10 fixture (played) vs the real file's video-only extraction (played) vs the full file (stalled): the video and container were fine — the **audio track** was broken.

Root cause: three bugs in the EBML-laced AAC path of the transmuxer, all in `MatroskaReader.expandLacing`/`Transmuxer.TrackState`:

1. **Laced frames collapsed onto one PTS.** A laced block has no per-frame timestamps; frames are spaced by the track's `DefaultDuration`. `expandLacing` only used the block's explicit `BlockDuration`, so laced AAC frames all got the block's timestamp (observed as groups of 8 frames at one PTS).
2. **EBML lacing size VINT width was decoded wrong.** The size-table bytes' width was keyed off the *last* byte's MSB (`while byte & 0x80 == 0`) instead of the *first* byte's leading-1 marker, so any size needing a multi-byte VINT (frames ≥ 128 B) was misread and the block fell back to a single concatenated frame.
3. **Signed-delta offset off by two.** Subsequent frame sizes are signed VINT deltas; the code used `value - 2^(7w-1) - 1` instead of `value - (2^(7w-1) - 1)`, shifting every frame boundary by 2 B (frame sizes 42,41,45,... came out 42,39,41,...). The frames still "fit" the payload so ffprobe listed packets, but the AAC data was corrupt (`Prediction is not allowed in AAC-LC`, decoder errors).

Fixes:
- `expandLacing(_:frameDurationTicks:)` spaces laced frames by the track's per-frame default duration (MKV ticks) when the block has no explicit `BlockDuration`; `TrackState.samples` passes `defaultDurationNs / timestampScaleNs`.
- The EBML lacing size table now decodes each VINT with the correct leading-1-marker width (via `EBML.readVarInt`) and the corrected signed-delta offset `+ 1`.

Verified: the real WEBRip's segment 0 now yields 490 continuous AAC packets (was 98), zero PTS gaps, audio duration 10.45 s == video 10.34 s, and `ffmpeg` decodes the transmuxed audio with no errors. On the iOS 26.3 simulator the full file plays through native AVKit (playhead advanced 0.3 → 15.7 s, `timeControlStatus = playing`). Regression test `expandsEbmlLacedAACFrames` uses real laced blocks from that file (1-byte and multi-byte VINT size tables) and asserts frame boundaries + per-frame timestamps. 78 tests green.

Also fixed during investigation (kept): `MKVHLSStream.readExact` re-asserts its byte-range priority every ~1 s while waiting so a deeper HLS forward buffer can't let far-ahead lookahead permanently starve the playhead's segment; HLS `preferredForwardBufferDuration` 12 s → 60 s; de-flaked `avFoundationLoadsGlobalTimelineAndSeeks`' load-sensitive wall-clock sleeps.

### 2026-08-16 — Stream tuning for slow/bursty swarms (MKV HLS buffer depth)

Diagnosed laggy MKV playback on the "How To with John Wilson S03" magnet (`a88f3ab4…`): the release is six ~2.1 GB MKVs (H.264 + E-AC-3, ~1.22 MB/s content bitrate) packed at **8 MiB pieces** with **Cues at each file's very end** (last piece, ~99.98%). Streaming serves only fully-verified pieces, so at the frontier each 8 MiB piece takes ~10-20 s to verify at the observed 0.3-0.8 MB/s swarm rate while holding only ~6.7 s of video, and the play button only enables once the tail Cues piece verifies. The direct remedies:

- `TorrentStreamSession`: HLS `preferredForwardBufferDuration` raised 12 s → 60 s (both `makePlayerItem`/`makePlayer`), so AVPlayer prefetches more of the 2 s cue segments during download bursts instead of draining at each piece boundary.
- `MKVHLSStream.readExact`: re-asserts the read's byte-range priority every ~1 s while waiting. A deeper forward buffer pipelines many concurrent segment reads, and a later far-ahead segment request classifies as a jump and `replacePriorities` wipes earlier requests — without re-assertion the playhead's own segment could starve permanently.
- `MKVHLSStreamTests.avFoundationLoadsGlobalTimelineAndSeeks`: replaced the two load-sensitive fixed 1 s sleeps with a deadline poll (`advancePlaying`) asserting playhead advance within 3 s. The old `> 20.5` after a 1 s sleep flaked on busy test hosts (decode startup eats the wall clock), independent of the buffer change.

Still open (not done): the fundamental mismatch is download rate (~0.4 MB/s live) vs content bitrate (1.22 MB/s) plus 8 MiB piece quantization; also `Torrent+Streaming.streamPriority` jump-wipe racing and the Cues-at-EOF streaming-availability gate (option 2/3 from the investigation).

### 2026-08-11 — Fix: player rotates to landscape, app stays portrait

The player never rotated because xtool hardcodes `UISupportedInterfaceOrientations = [portrait]` for iPhone in its generated Info.plist (PackLib/Planner.swift), and the repo's Info.plist didn't override it, so the whole app was portrait-locked. The fix advertises landscape in the plist and gates it at runtime so only the presented player rotates.

- `Info.plist`: added `UISupportedInterfaceOrientations` = Portrait + LandscapeLeft + LandscapeRight (xtool merges this over its portrait-only default).
- `OrientationManager.swift` (new): `AppDelegate.application(_:supportedInterfaceOrientationsFor:)` returns `.portrait` normally and `.allButUpsideDown` while the player is presented (`OrientationLock.playerPresented`); iPad keeps `.all` to preserve its existing behavior. UIKit usage guarded by `#if os(iOS)` so the macOS build still compiles.
- `stupid_torrent_clientApp.swift`: `@UIApplicationDelegateAdaptor(AppDelegate.self)` (iOS only).
- `Views.swift`: `PlayerView` flips `OrientationLock.playerPresented` on appear/disappear, so the full-screen cover can rotate while the torrent list stays portrait. `AVPlayerViewController` on iOS 16+ rotates automatically once the presenting context supports landscape, so no player-specific orientation code is needed.

Verification: `swift build` (macOS) and `xtool dev build` clean; the packed app's Info.plist now lists the three orientations. Not yet verified on-device (device locked during deploy; install succeeded).

### 2026-08-10 — Feat: preserve native AVKit controls for sparse MKV seeks

The replacement-item MKV seek path decoded the correct target frame but could not give `AVPlayerViewController` a global progress clock: each decoder-safe fMP4 segment starts near local zero, and AVKit observes the current item rather than `TorrentSeekingPlayer.currentTime()`. Cue-indexed MKVs now use one static full-duration VOD HLS presentation over a loopback-only HTTP server. The playlist owns the global movie timeline, while every requested cue interval is independently transmuxed with local decode timestamps and preceded by `EXT-X-DISCONTINUITY`. One stable `AVURLAsset`/`AVPlayerItem` therefore survives every native scrub, preserving the native timeline, transport controls, fullscreen, and PiP behavior without downloading intervening MKV payload.

- `MKVHLSStream` prepares from the verified Matroska head and Cues, selects the same retained default video/audio tracks as `MKVRemuxer`, publishes a complete VOD playlist and init segment, and generates only requested cue-to-cue media ranges. Segment generation is serialized so HLS lookahead cannot replace the active torrent priority window, cancellation stops unavailable reads, legal non-Cluster Segment children are skipped structurally, malformed timelines fail loudly, and segment/cache sizes are bounded.
- `HLSLoopbackServer` binds only `127.0.0.1`, uses unique session paths, supports GET/HEAD and single byte ranges, detects disconnected clients while target pieces are pending, and sends media without building another full response copy. `TorrentStreamSession` retains one server/asset, waits for the prioritized Cues index on partial downloads, and makes stop/cancellation terminal so a dismissed view cannot recreate playback.
- `TorrentItem` retains asynchronous per-file MKV capability checks so detail-view recreation cannot lose them. Partial MKV play buttons remain disabled until HLS preparation validates usable Cues; missing/invalid Cues keep the button disabled until the torrent completes. Completed MKVs can use the exact complete-file fMP4 path. The app-owned `SegmentedPlayerView` and production replacement-item selection were removed, so every player the UI can open uses native controls.
- Regression coverage now proves sparse head+Cues preparation, rejection of a Cues-less partial MKV, no reads from an intervening media interval, local `tfdt` reset at each HLS segment boundary, a 30.023-second AVFoundation timeline, two completed seeks on the same item with playback advancing after both, HTTP HEAD/range behavior, and cancellation while Cues are unavailable. The full suite has 77 tests across 16 suites.
- Throttled production harness: `long30.mkv` started HLS playback with 5/11 pieces initially verified, fetched the sparse Cues piece, played while 7/11 were verified, then a seek to 25 seconds prioritized the target tail and resumed at 25.9 seconds after those pieces verified (`SEEK OK`).
- iOS 26.3 simulator with native `AVPlayerViewController`: the MTP item showed the full `1:47:39`; native scrubs decoded visibly different frames at `20:19` and `1:05:34`; the second native clock continued past `1:05:59` without resetting or replacing the global timeline. After resume revalidation left the torrent genuinely partial at 96/1016 pieces (9%), the row capability check enabled its button and opening it still produced native AVKit controls, a full `1:47:39` timeline, and advancing video. `xtool dev run --simulator` built and installed successfully.

### 2026-08-10 — Fix: latest target wins across repeated in-progress MKV seeks

Native AVKit scrubbing emits several `AVPlayer.seek` calls while the thumb moves. A newer call could arrive while an earlier far seek was still loading its Cues-selected cluster; the old preparation could then replace the player item after the newer seek, and because the first far seek had paused playback, a replacement seek also lost the original playing state. After that fix, a completed first seek followed by a second seek still failed: AVFoundation's estimated duration for the first partial segment could contain the second movie-time target, so the player treated it as a local seek and made that sequential transmux source walk through the unavailable intervening MKV instead of jumping via Cues. The fresh segment also exposed its rebased local clock to AVKit, resetting the native progress bar to zero even though the correct target frame was playing. Separately, every stream jump remained in `PiecePicker.priority`, so sequential seeks downloaded obsolete target windows before the latest target.

- `TorrentSeekingPlayer` now assigns every seek a generation, cancels pending preparation before handling the new target, and rejects stale work after every suspension and completion callback. Every partial-MKV user seek prepares a fresh Cues-based segment; estimated segment duration is no longer used to absorb later movie-time seeks. The player keeps the pending playhead on the newest target and carries the original resume intent through replacement seeks.
- Segmented MKV playback now uses app-owned SwiftUI controls over an `AVPlayerViewController` with its item-based controls hidden. The slider reads `TorrentSeekingPlayer`'s global movie clock and emits one seek when scrubbing ends, while AVFoundation keeps the replacement item's decode clock local. Non-segmented media retains native AVKit controls. A proposed fMP4 `edts`/`elst` mapping was rejected after simulator playback jumped from `1:15` to `10:06` in five seconds when AVFoundation reapplied the edit during the paused-to-playing transition.
- `PiecePicker.replacePriorities` and `Torrent.streamPriority` replace prior stream windows for each jump while preserving additive low-priority lookahead during ordinary sequential playback.
- Regressions cover a second far seek superseding a delayed first seek, a completed first seek followed by a second seek, playback resumption, and replacement of old picker windows. All 71 tests pass; `xtool dev build` passes. The updated app was installed over the active iOS 26.3 simulator download: the first custom seek landed at 22% and advanced from `23:52` to `24:04`; the second landed at 67% and advanced to `1:12:15` without resetting.
- `docs/handover-native-avplayer-mkv.md` records the direct-Matroska limitation, current transmux/segmented-seek architecture, native-controls clock conflict, rejected approaches, simulator evidence, acceptance criteria, and possible stable-global-asset/HLS research paths.

### 2026-08-10 — Fix: Cues-based far seeking for partial MKVs

The declared-duration `AVPlayerItem` fixed the native timeline display but not AVFoundation's internal partial-asset timeline. A native seek to 25 s while only 13.3 s of fragments were readable was clamped to exactly 13.3 s before the loader received any target-range request; the existing `farSeekServesOnceTargetVerifies` test only exercised a virtual byte offset directly and missed this player-level behavior.

- `MatroskaParser` now reads the Cues location advertised by `SeekHead` and preserves each `CueTrack` position rather than overwriting multiple track positions within a CuePoint.
- `TransmuxStreamSource.prepareForSeek` fetches the Cues element, selects the retained video track's keyframe at or before the requested time, prioritizes only that cluster, resets sequential generation at it, and returns the cluster's movie-time offset. The target segment's DTS and PTS are rebased to zero, and its virtual length/range estimates are relative to the target cluster rather than the original file start.
- `TorrentSeekingPlayer` intercepts all public `AVPlayer.seek` overloads used by native AVKit controls. A far seek pauses the old segment while preserving the requested playhead during target-piece buffering, prepares an isolated transmux source and uniquely-identified asset, waits for that exact asset to become playable, replaces the current item, translates movie time to segment-local time for AVFoundation, and resumes playback if it was playing. The player adds the cue offset only when reporting `currentTime()`; the item clock remains local so AVFoundation's decoder does not see global timestamps.
- Far seeking is capability-gated: a partial MKV without Cues uses a normal player item and its raw readable-fragment duration, so the native scrubber cannot select unavailable movie regions. Once the file is complete, its precomputed layout enables full seeking even without Cues.
- Playback all-to-end responses remain open until cancellation, the current verification frontier, or actual EOF, and briefly suspend after each 4 MiB so AVFoundation can consume and cancel them instead of the remuxer monopolizing generation of a complete multi-gigabyte file. Loader tasks are tracked and cancelled with their AVFoundation requests so an obsolete item cannot continue reading a reset source.
- Audio tracks use their sample-rate timescale, and laced AAC frames without an explicit Matroska duration receive AAC's exact 1024-sample duration. This avoids zero-duration audio samples that macOS tolerated but iOS could reject.

Player-level regression `farSeekThroughPlayerRequestsTarget` starts with only the 300 KiB head verified, reveals Cues and target-onward bytes only when prioritized, preserves the pending 25.0 s playhead, and lands there without verifying the intervening range. It also verifies that parsed Cues include the retained video track. `cuesLessPartialSourceDisablesFarSeeking` verifies that a Cues-less partial source disables far seeking while its complete equivalent remains seekable. Real MTP harness: playback advanced from 5.3 s, sought to 5000 s, resumed at 5000.7 s, and continued to 5009.0 s (`SEEK OK`, declared duration still 6459.2 s). Native simulator playback previously stopped at 1.03 s because the 4 MiB all-to-end cap falsely completed the playback request; paced playback responses then played continuously past 34 s. Full suite green; `xtool dev build` green; installed and launched on the iOS 26.3 simulator.

### 2026-08-10 — Fix: prevent overlapping MKV audio tracks

The MTP MKV has three AAC tracks: the default 5.1 movie mix and two non-default stereo commentary tracks. `MKVRemuxer` previously emitted every supported audio track as an independently enabled MP4 track without an alternate group, so AVFoundation mixed all three during playback. The remuxer now carries one enabled, supported track per media type, preferring Matroska's `FlagDefault` track and otherwise the first eligible track. This intentionally omits alternate audio tracks because the app does not yet provide an audio-track selector.

Added `selectsOnlyDefaultAudioTrack`, covering disabled/default/non-default selection. The real MTP `stream-test` now reports `audioTracks=1` while retaining the six-channel default selected by the parser. Full suite: 66 tests green; `xtool dev build` green.

### 2026-08-10 — Fix: prompt partial-MKV startup with the declared movie duration

AVFoundation derives fragmented-MP4 duration from the fragments it can currently read, so a partial MKV's raw `AVAsset.duration` only covers the downloaded prefix and its all-to-end duration probe previously waited at the verification frontier. Header mechanisms (`mehd`, nonzero track durations, and `sidx`) do not change that behavior.

- MKV/MKA all-to-end loader requests now finish after serving the current readable frontier, allowing AVFoundation to complete its probe and re-request data later. Raw MP4 behavior is unchanged, and bounded far-seek requests still wait for their target bytes.
- `TorrentStreamSession.makePlayerItem()` reads the duration already declared in the Matroska head and returns an `AVPlayerItem` that exposes it to native player controls. The app and `stream-play` now use this item, so the timeline shows the full movie duration even while the asset itself only sees the verified prefix.
- Complete-file layout and `sidx` calculations now exclude dropped tracks. The MTP file contains subtitle-only clusters; advertising those as fMP4 fragments caused generation to return empty bytes and trapped the loader at the first such cluster. Empty source reads are also rejected defensively.
- The disproven experimental `mehd` changes were removed. The CLI `stream-test` now prints raw asset and player-item durations separately.

Verified with the loader-path `long30.mkv` regression: the partial duration probe completes in about 0.5 s (asserted below 2 s), reports readable media, and the player item reports the declared 30.023 s while `farSeekServesOnceTargetVerifies` remains green. The real MTP harness reports `PLAYER ITEM: duration=6459.1967s`; its dual-torrent raw asset duration remains unstable (`37.871s` in the final run), so it is not used for player UI. Full suite remains green; `xtool dev build` green.

### 2026-08-10 — Feat: group each torrent's files in its own directory under Downloads

Each torrent's data now lives in `Documents/downloads/<display name> <8-char hash prefix>/` instead of being written flat into `Documents/downloads/` (multi-file torrents were previously only grouped by their internal `file.pathString` structure, so two torrents sharing a filename collided). `TorrentStore` gained `torrentDirectory(for:)` (sanitized display name + hash prefix for uniqueness); `add(metainfo:)` passes it to `Torrent(directory:)` and `Storage.loadVerifiedCount`, and `remove(_:)` deletes the whole per-torrent directory (data + `.verified` sidecar) instead of reconstructing file URLs. The engine needed no changes — `Storage` already scopes files and the resume sidecar under its `directory` (`Storage.swift:26,116`). Note: existing downloads at the old flat layout are not migrated (early-stage dev app; they will just re-download).



A seek beyond the downloaded frontier of a partial MKV answered the loader's bounded request with nothing and AVPlayer reverted to the buffered position, even as the seek target's pieces downloaded. Two changes:

1. **`TorrentStreamSession` loader**: bounded (seek / read-ahead) requests now **wait** for their bytes (poll like all-to-end, finishing at source EOF) instead of finishing empty — so a far seek's range is served the moment it verifies, and AVPlayer resumes at the target.
2. **`TransmuxStreamSource.prioritize`**: ranges beyond the generated layout now jump-prioritize the estimated MKV position (`firstClusterOffset + (virtual − initSize)`, since the virtual file ≈ MKV after the init) rather than the sequential frontier — so the seek target downloads ahead of playback order.

Verified on a 30 s MKV with a throttled seeder: partial download (5/11), `stream-play --seek-to 25` — the playhead resumes at 25.0 s and plays to 29.9 s once the region downloads (previously stuck at the 13.3 s frontier). New hermetic test `farSeekServesOnceTargetVerifies`: a far target reads as unavailable until its bytes verify, then serves the exact reference bytes. 63 tests green.

### 2026-08-09 — Feat: sidx-based precise seeking for complete MKVs

Complete (fully-verified) MKVs now get exact seeking: when the whole file is verified, a structural scan of the cluster headers sizes every fragment (no payload retention), the init segment carries a `sidx`, and the transmuxer serves direct jumps from the precomputed layout (exact content length, byte-range serving, prioritization). Partial files keep the sequential streaming path (no sidx — future fragments are unknown).

- `MatroskaParser.scanClusterLayout` (public) — parses a cluster's block headers + frame sizes into per-track sample counts and mdat size, without materializing sample data.
- `MKVRemuxer.fragmentSize`/`fragmentDuration`/`sidxReferences(mkvBytes:)`/`initSegment(withSidx:)` (public) — deterministic fragment sizing (every trun now carries composition offsets, so moof size is a pure function of sample count) and sidx emission.
- `TransmuxStreamSource` — complete-file mode builds the layout once at head parse (only when the whole MKV is verified), computes fragment virtual offsets against the final init (ftyp+moov+sidx), and serves direct jumps via a bounded fragment cache; `fileLength`/`reachesEOF`/`prioritize` use the layout. Streaming mode unchanged.

Fixed a latent streaming bug surfaced while testing: `readClusterRange` clamped a cluster's `elementEnd` to the read window, so a cluster larger than the window looked "complete", `parseCluster` failed on truncated bytes, and the cursor skipped past the real cluster boundary (generation stalled ~1 fragment before the frontier). It now reports the true `elementEnd` so callers grow their window / wait for verification.

Verified hermetically (virtual file == reference remux, with and without sidx; sequential streaming as bytes verify; exact content length) and on a **VBR** 30 s MKV (2 s high-bitrate + 28 s black, where content-length interpolation would land wrong): `stream-play --seek-to 25` lands at 25.8 s and plays to 30 s (`SEEK OK`). 63 tests green.

### 2026-08-09 — Fix: correct MKV playback duration/timeline through the loader

In-app MKV playback stalled at ~8.3 s (AVAsset reported `duration=8.333s` for a 30 s file, capping playback and seeks). Three interacting bugs, found by bisecting the loader-path duration against ffmpeg's own `-movflags frag_keyframe+empty_moov` output:

1. **`TransmuxStreamSource.fileLength` returned just the 128 KB margin** when the head hadn't been parsed yet (`mkvLength` was still 0). The loader used it for `contentLength` *and* as the all-to-end serve bound, so AVAsset saw a 128 KB file (~8.3 s). `fileLength` now ensures the head is parsed first, so `contentLength = mkvLength + margin`.
2. **The loader capped all-to-end requests at `requestedLength`** (AVPlayer's initial 128 KB buffer hint). Changed to serve unbounded (the hint is not a bound); the request now finishes at `reachesEOF`/file end.
3. **Coarse per-track timescale (1000) made AVAsset mis-estimate duration.** Video now uses a standard 16000 timescale (timestamps ×16, exact since 16000 = 1000·16), audio keeps the MKV tick scale; `mvhd` uses 1000 regardless. With the file-based path this alone fixed duration; all three together fixed the loader path.

Verified: `stream-test` reports `ASSET: duration=30.0s playable=true` (complete download), seeks to 20 s land and resume on a 30 s MKV, and — decisively — the **iOS app plays the transmuxed MKV through native AVPlayer** on the simulator (screenshots 5 s apart differ by 28.95%, i.e. the testsrc pattern is rendering). 63 tests green.

### 2026-08-09 — Feat: rip out VLCKit, route MKV to AVPlayer (Gates 5)

VLCKit is gone. `.mkv`/`.mka` now play through native AVPlayer via the transmuxer (`PlaybackKind.vlc` removed; mkv/mka → `.avPlayer`; `Views.swift` routes every streamable file to `PlayerView`). Deleted: `Sources/VLCBridge/` (MKVPlayerView, MKVStreamSession), `Sources/Streaming/TorrentSeekableInputStream.swift`, `Sources/Streaming/TorrentHTTPServer.swift`, their tests, the `MobileVLCKit` binary target + `VLCBridge` target + linker settings in `Package.swift`, and the gitignored `Vendor/` framework. The iOS app now builds at **3.3 MB** (was 225+ MB) with no embedded framework, and launches in the iOS 26.3 simulator. `docs/mkv-streaming.md` marked superseded; `docs/planning.md` and `docs/mkv-avplayer-transmuxer.md` updated. 63 tests green (removed the VLC-specific suite).

### 2026-08-09 — Feat: stream MKV through AVPlayer via the transmuxer (loader integration)

The transmuxer now drives real `.mkv` playback: `TorrentStreamSession` routes Matroska files to a new `TransmuxStreamSource` (a `TorrentStreamSource` presenting the virtual fragmented MP4) and serves it through the existing `AVAssetResourceLoaderDelegate`, so MKV playback uses the same AVPlayer/PiP path as MP4.

- `StreamDataSource.swift` — `TorrentStreamSource` gained `reachesEOF(fileIndex:offset:)`; the loader finishes all-to-end requests when the source is exhausted (the transmuxer's virtual length is an estimate, so EOF can't come from the byte count).
- `TransmuxStreamSource.swift` (new, actor) — parses the MKV head from a growing verified prefix (clamped to the real file length), builds the init segment + `MKVRemuxer`, then generates one fMP4 fragment per MKV cluster on demand from verified bytes. Fragment reads are sized to the verified run (a window must never extend past the download frontier — this was the "5s startup / never generates the next fragment" bug). `reachesEOF` = the whole MKV has been consumed. Content length = MKV size + 128 KB headroom (a 2 MB margin had inflated AVPlayer's buffer heuristics and produced a wrong duration).
- `TorrentStreamSession.swift` — `TorrentResourceLoaderDelegate` now takes a `TorrentStreamSource` (the MP4 path uses `TorrentStreamSourceAdapter`); the all-to-end loop breaks on `source.reachesEOF`.
- `Torrent.swift` — MSE/PE (BEP 10) handshake now retries plaintext on TCP when the encrypted attempt fails. Plaintext-only peers (aria2) close the connection after the crypto preamble rather than sending a plaintext handshake, so the in-session fallback never fired — outbound TCP never reached such peers. This is why the hermetic aria2 seeding broke after MSE landed.
- `torrent-cli` — `stream-test`/`stream-play` select MKV/MKA files (`playbackKind != .none`).

Hermetic proof (throttled aria2 seeder, 656 KB / 30 s MKV, `--seed-until 300000` → 5/11 pieces): `stream-test` reports `ASSET: duration=30.0s playable=true`; `stream-play` starts ~1 s and advances 1 s/s through the transmuxed stream. Playback stalls at the downloaded frontier only when the parallel download stalls — reproduced identically on the MP4 path (pre-existing dual-torrent + throttled-seeder harness flakiness, unrelated to the transmuxer). 79 tests green, including new `TransmuxStreamSourceTests` (virtual file == full remux, progressive streaming as bytes verify, exact seek within the generated region).

### 2026-08-09 — Feat: MKV → fMP4 transmuxer core (Gates 0-2: EBML, init segment, fragments)

First working slice of the Matroska → fragmented-MP4 transmuxer (the AVPlayer-native MKV path in `docs/mkv-avplayer-transmuxer.md`, replacing VLCKit). Pure Foundation in `Streaming`; no VLC. Hermetic gate: all five ffmpeg MKV fixtures (H.264+AAC, H.264+B-frames, HEVC Main 10, E-AC-3 5.1, AC-3) remux to fragmented MP4s that **AVFoundation loads and decodes on the macOS host** (`AVAsset.isPlayable`, correct ~3s duration, `AVAssetReader` pulls video + audio samples for every fixture).

New files in `Sources/Streaming/`:
- `EBML.swift` — EBML primitives over `Data`: VINT/size/ID parsing, element headers, ints/floats/strings. Key subtlety: element IDs carry the VINT marker bit (unlike size fields).
- `MatroskaReader.swift` — `MatroskaParser`: head parse (EBML header, Segment, Info → timestampScale/duration, Tracks → codec/codecPrivate/DefaultDuration/params, Cues), cluster + SimpleBlock/Block/BlockGroup parsing, lacing expansion (Xiph/fixed/EBML), and `readClusterRange` for incremental iteration. `MKVBlock` timestamps are confirmed **presentation** times stored in decode order (verified against ffprobe on the B-frame fixture).
- `MP4Muxer.swift` + `MP4Muxer+Fragments.swift` — ISO-BMFF writer: ftyp/moov (mvhd/tkhd/mdhd/hdlr/minf/stbl/stsd + mvex/trex), sample entries avc1/hvc1 (CodecPrivate copied verbatim as avcC/hvcC — it *is* the record, per spec), mp4a (esds wrapping the AudioSpecificConfig), ec-3/ac-3 (dec3/dac3 built from the E-AC-3/AC-3 syncframe header), moof/mfhd/tfhd/tfdt/trun + mdat, and a `sidx` builder for later seek support.
- `Transmuxer.swift` — `MKVRemuxer`: converts clusters to samples (DTS = running sum; composition offsets = PTS − DTS), one fragment per cluster, audio frames forced to sync. B-frame tracks use DefaultDuration for a monotonic DTS (composition offsets preserve exact PTS); audio and no-B-frame video use exact PTS deltas (no DefaultDuration → first-sample-duration bug fixed this way).

Fixes that `ffprobe` + AVAsset bisection (swapping boxes against ffmpeg's own `-movflags frag_keyframe+empty_moov+default_base_moof` output) surfaced:
- EBML element IDs include the marker bit (my VINT reader was stripping it → `not a Matroska`).
- `dref` is a FullBox (was missing version+flags) and its `url ` entry must be *inside* dref, not a sibling (this was the "0 tracks" / not-playable bug).
- `esds` was double-wrapped; audio sample entry was missing 4 bytes (version+revision+vendor); `stsz` was missing its sample_count field; `tkhd` flags were written as a data field, shifting the box.
- mvhd/tkhd/mdhd durations must be 0 for fragmented files (AVFoundation sums them with the fragment duration → doubled playback length).

Reference implementations cloned into `third-party/` (gitignored): `Vanilagy/mediabunny` (MKV demux + fMP4 mux, primary), `webmproject/libwebm` (EBML), `shaka-project/shaka-packager` (sparse: webm demux + mp4 mux), `DolbyLaboratories/dlb_mp4base` (dec3/dac3 layouts). Empirically verified 2026-08-09 (see `docs/mkv-avplayer-transmuxer.md` Verification log): AVFoundation decodes E-AC-3/AC-3 in ISO-BMFF on macOS + iOS 26.3 sim, and AVC/HEVC/AAC CodecPrivate is the config record verbatim.

Next: wire the transmuxer into `TorrentStreamSession` so `.mkv` streams through AVPlayer (virtual-fMP4 byte-range serving), then seeking (sidx), live/partial, app routing, and VLCKit removal.

### 2026-08-09 — Feat: prefill magnet link from clipboard when the add sheet opens

Opening the "Add torrent" sheet now reads the pasteboard and, if it parses as a valid magnet link via `MagnetLinkParser.parse`, prefills the magnet field so the user can tap Add directly. A new `clipboardString()` helper wraps `UIPasteboard`/`NSPasteboard` behind the platform `#if`, mirroring the existing `copyMagnet()` pattern. Non-magnet clipboard contents are ignored and the field stays empty.

### 2026-08-09 — Fix: keep loopback HTTP socket I/O off Swift's cooperative executor

Opening the partially-downloaded Backrooms MKV failed immediately with VLC's `Could not open http://127.0.0.1:...: Unknown error`, while the completed smoke fixture played. The same issue made all eight parallel `TorrentHTTPServerTests` hang: blocking BSD `accept()`, `read()`, and `write()` calls ran directly in unstructured Swift tasks, so active torrent peers or concurrent server tests could exhaust the cooperative executor before the loopback server responded. `TorrentHTTPServer` now bridges blocking socket operations through GCD-backed checked continuations. The HTTP tests remain parallel and complete, exercising the production concurrency behavior rather than hiding it by serializing the suite.

Directly probing the live Backrooms server exposed a second large-file-only issue: an un-ranged `HEAD` request incorrectly took the 2 MB initial-GET lookahead path, returning `206` and a 2 MB `Content-Length` instead of the real 4.78 GB size. The lookahead response is now GET-only; HEAD always reports `200` with the full length. The HEAD test now uses a synthetic 4.78 GB declared length so this cannot regress behind the prior 200 KB fixture.

The HTTP framing was also corrected on both sides of the tests: request headers are now read through the full `\r\n\r\n` delimiter instead of stopping after any CRLF, and the test client preserves response-body bytes received in the same read as the headers. Previously fragmented Range headers could be ignored by the server, while coalesced response bytes made the client wait forever for bytes it had already discarded.

VLCKit debug logging then showed the live Backrooms stream being detected as corrupt MPEG-PS (`mpg123`/`mpeg2video`, repeated `garbage at input`) instead of Matroska. A direct range read confirmed byte zero was all zeros even though the resume sidecar marked piece 0 verified; this was the known stale sidecar left after the sparse file had previously been deleted/recreated. Streaming now SHA-1 revalidates each verified piece lazily before serving it for the first time in a process. A mismatch clears and immediately persists the verified bit, requeues the piece at jump priority, and withholds corrupt bytes until a valid piece is downloaded. If the torrent had been considered complete and its run loop already exited, invalidation restarts it so the stale piece can actually be repaired.

The status now stays honest too: `Torrent.run()` re-verifies the pieces the resume sidecar marked verified before trusting them. A "complete" torrent whose data file was deleted/recreated (sparse at full size, so a size check can't catch it) has its stale bits cleared at startup and falls back into downloading — the detail view shows the real progress instead of "Complete", and the corrupt bytes are repaired before they can reach a player. Partial torrents re-verify restored pieces in the background for the same reason. The race where an invalidation landed during a previous `run()`'s teardown and the restart was swallowed is fixed by `ensureStreamingRepair()`, which waits for the teardown to finish before starting a fresh run.

`MKVStreamSession` now surfaces the torrent's verified fraction (`downloadProgress`), and the player shows "Buffering — N% downloaded" while VLC is stalled on a still-downloading or repairing file, instead of an endless bare spinner. Verified on the simulator: the repaired Backrooms file plays and shows the buffering percentage during the final repair pass; a fully-verified MKV plays with controls, no spinner.

Opening a player for a *downloading* torrent could show a blank full-screen cover with no controls: `TorrentDetailView` is presented via `navigationDestination(for: TorrentItem.self)`, and `TorrentItem` is `@Observable`, so every 1 s status tick recreated the detail view and reset its `@State` — the cover then presented with `activeKind`/`activeFileIndex` nil (a fresh `openPlayer` set them, but a re-init wiped them before the cover content built; a complete torrent like media.mkv never re-inited, which is why it worked). Player presentation now lives on the stable `TorrentStore.pendingPlayback` (`PlaybackRequest`) and the `.fullScreenCover(item:)` is attached to `ContentView`'s navigation stack, so a recreated detail view can't break it. The `#if !os(iOS)` host build keeps its local `.sheet` presentation.

The player's `refreshState()` showed a loading spinner during normal playback: libVLC reports `.buffering` for HTTP/streaming input even while frames are rendering, and the state mapping translated that straight to the buffering UI. The mapping now treats an advancing position as the reliable "actually playing" signal (falling back to `.buffering` only when playback is requested but the position is frozen), so the spinner and Play button only appear during genuine buffering — initial load or a stall on not-yet-verified bytes — alongside the "Buffering — N% downloaded" progress text.

Seeking felt broken/laggy: the seek slider called `session.seek` (a `VLCMediaPlayer.time` set, which is a fresh HTTP range request + demux re-sync on the torrent file) on *every* drag tick, flooding VLC's input for a large MKV. The scrub now records the drag position in `scrubTarget` (so the thumb follows the finger) and issues a single seek via a 400 ms debounce after the last movement, then clears the target so the slider tracks real playback again. Verified: dragging to ~31% of a 110-minute MKV seeks there and continues playing.

### 2026-08-08 — Fix: full pipelines for peers on exhausted pieces (distinct missing blocks per peer)

Follow-up to the endgame re-request fix. The log showed 6,196 refills stuck at `requesting 1 blocks` while the download depended on one seeder (`185.21.216.198` = 37k/52k refills). Root cause: `nextBlockRequest` returned the same missing block to a peer on every refill, and `refillPipeline`'s `guard !outstanding.contains(key) else { break }` then truncated that peer's pipeline to **one** block per round-trip — peers on a near-complete piece (cursor exhausted) contributed a trickle while the single real seeder carried the swarm.

**Changes**:
- Shared `BlockKey` type (`BlockKey.swift`; was file-private in both `Torrent.swift` and `PeerSession.swift`).
- `PeerSession.outstandingKeys` exposes the peer's in-flight set; `nextBlockRequest`/`nextBlock(in:excluding:)` serve **distinct** blocks per peer — the cursor-advance path skips excluded blocks, and the missing-block scan skips both excluded and already-received blocks.
- Bounded endgame redundancy: `outstandingCounts` (per-block request count, incremented in `registerOutstanding`, decremented by the new `unregisterBlock` on receive/peer-drop/piece-complete) caps a missing block at `maxMissingRedundancy` (2) concurrent requests, so a block only a dead peer holds doesn't flood every pipeline — peers that can't help fall through to the next piece (or a fresh allocation).
- `refillPipeline` guard `break` → `continue` (the excluding set makes duplicates unreachable; the guard is now only defensive).

**Verification**: 62 tests green. Live (QxR swarm): zero `requesting 1 blocks` (all refills full 48-block pipelines), piece 194 — previously stuck >60s — verified immediately, steady ~350-730 KB/s (swarm-seeder-bound, not engine-bound).

### 2026-08-08 — Fix: "fast download but nothing verifies" (stalled pieces never re-requested)

## 2026-08-06 — Project docs scaffold (Phase 1 prep)

- Created `AGENTS.md` with tech stack, required rules (read planning/implementation notes before changes, update notes before commit, verify with Big Buck Bunny via `torrent-cli`), coding style, and commands.
- Created `docs/planning.md` capturing all locked-in decisions:
  - From-scratch pure-Swift BitTorrent engine (no libtorrent), modeled on webtorrent + anacrolix/torrent.
  - Full scope v1 (magnet + `.torrent`, sequential/priority streaming, seeding, per-file selection); DHT/µTP/encryption/webseeds deferred.
  - Big Buck Bunny (info hash `dd8255ecdc7ca55fb0bbf81323d87062db1f6d1c`) as the live verification torrent; UDP-tracker-only, so UDP tracker support is scheduled into Phase 3.
  - macOS `torrent-cli` validation-first workflow; 8 implementation phases with gates.
- Created this `docs/implementation-notes.md`.
- Next: Phase 1 scaffold (Package.swift with `Bencode`/`TorrentCore`/`Streaming`/`StupidTorrentClientApp`/`torrent-cli` targets, xtool.yml, custom Info.plist, gitignore, clone references into `third-party/`).

## 2026-08-06 — Plan revision: hermetic testing, unit-test gates, tracker reliability, status fan-out

Addressed review feedback in `docs/planning.md` and `AGENTS.md`:

1. **Hermetic testing added** (new section): `TorrentTestingSupport` test target with mock HTTP tracker, mock UDP tracker, peer injector (`Client.addPeer`), and a synthetic torrent generator. The seeding fixture is an existing battle-tested package (`webtorrent` npm from the `third-party/` clone, `aria2c` fallback) serving the BBB fixture over loopback — so our wire protocol is validated against a correct implementation deterministically, not the flaky live swarm. Live swarm stays as the final integration gate. BBB seed cache (`third-party/seeder-cache/`, gitignored) enables offline iteration after one-time population.
2. **Unit-test surface strengthened**: phases 3-5 now carry explicit fixture-based test gates (PeerWire codec round-trip + malformed framing; HTTP/UDP tracker announce encode/decode + response parsing; piece->file offset layout; bitfield persistence; ut_metadata chunking/assembly + SHA-1).
3. **Tracker reliability verified**: probed both BBB UDP trackers live on 2026-08-06 — `tracker.opentrackr.org:1337` (HTTP+UDP) and `explodie.org:6969` (UDP) both UP. Canonical magnet updated with fallback trackers (`open.stealth.si:80`, `tracker.torrent.eu.org:451`); engine cycles/retries trackers.
4. **Status fan-out designed**: `StatusBroadcast` actor (multi-subscriber, current-value, replay-on-subscribe) replaces raw single-subscriber `AsyncStream`; SwiftUI observes a main-actor `@Observable` `TorrentStore` snapshot.
5. **Wording + disk space**: `Streaming`/app may use AVFoundation/AVKit (only `TorrentCore`/`Bencode` are dependency-free) — fixed in AGENTS.md and planning.md. Storage now includes a disk-space guard (fail loudly on ENOSPC).
6. **Confirmed**: `-ST0001-` peer id convention and IPv6 decode-ignore scoping are fine as-is.

Next: Phase 1 scaffold (Package.swift with `Bencode`/`TorrentCore`/`Streaming`/`StupidTorrentClientApp`/`torrent-cli` targets + `TorrentTestingSupport`, xtool.yml, custom Info.plist, gitignore, clone references into `third-party/`, commit the BBB `.torrent` fixture).

## 2026-08-06 — Phase 1 scaffold + Phase 2 (bencode / metainfo / magnet)

### Phase 1 — Scaffold (done)
- Generated the project with `xtool new stupid-torrent-client` (temp dir, merged into the workspace keeping `AGENTS.md` + `docs/`).
- `Package.swift`: one library product `stupid_torrent_client` (targets `stupid_torrent_client` app target) + `torrent-cli` executable product (xtool ignores executables). Targets: `Bencode`, `TorrentCore` (dep: Bencode), `Streaming` (dep: TorrentCore), `stupid_torrent_client` (SwiftUI `@main`, deps: TorrentCore, Streaming), `torrent-cli`, `TorrentTestingSupport` (path `Tests/TorrentTestingSupport`), test targets `BencodeTests`, `TorrentCoreTests`. swift-tools 6.0; platforms iOS 17 / macOS 14.
- `xtool.yml`: bundleID `com.stupidtech.stupid-torrent-client`, product `stupid_torrent_client`, `infoPath: Info.plist`.
- Custom `Info.plist`: `UIBackgroundModes` audio, `magnet` URL scheme, `UIFileSharingEnabled`, `LSSupportsOpeningDocumentsInPlace`, ATS `NSAllowsArbitraryLoads` (for HTTP tracker announces via URLSession), `NSLocalNetworkUsageDescription`.
- `.gitignore` updated (`/third-party/`, `/seeder-cache/`). `git init` (no commit yet).
- Committed fixture `Fixtures/big-buck-bunny.torrent` (21KB, from webtorrent.io).
- Reference clones in gitignored `third-party/`: `webtorrent` (JS), `anacrolix-torrent` (Go).
- Gate passed: `swift build`, `swift build --product torrent-cli`, `swift test` (placeholder tests).

### Phase 2 — Bencode + Metainfo + Magnet (done)
- `Bencode`: strict decoder (rejects leading zeros, `-0`, trailing data, truncation, excessive depth) + canonical encoder (dict keys byte-sorted). `Bencode.rawValue(forKey:in:)` slices the raw info-dict bytes for info-hash computation (mirrors anacrolix `InfoBytes` + strict `ReadEOF`).
- `Metainfo` (+ `TorrentFile`): parses `.torrent` per BEP 3, mirroring anacrolix behavior — raw info bytes -> SHA-1 info hash (CryptoKit `Insecure.SHA1`), `name.utf-8` over `name`, `files` precedence over single `length`, per-file offsets, `trackerTiers` from `announce-list`/`announce` with override semantics. `FileLayout`-style helpers: `byteRange(ofFileAt:)`, `pieceRange(forByteRange:)`, `location(piece:pieceOffset:)` for pieces spanning file boundaries.
- `MagnetLinkParser`: mirror anacrolix — scheme must be `magnet`, first `xt=urn:btih:` wins, hex(40)/base32(32) decode, `dn` first value, `tr` list, `xs`; `+` decodes to space (Go `url.ParseQuery` semantics).
- Tests (14, all green): bencode round-trip/malformed/depth/raw-slice; BBB fixture parses to info-hash `dd8255ecdc7ca55fb0bbf81323d87062db1f6d1c`, 1055 pieces, 3 files, 8 announce tiers; piece-spanning file mapping across srt->mp4 and mp4->poster boundaries; magnet hex + base32 parse.
- `TorrentTestingSupport` gains a `Fixtures` helper (locates `Fixtures/` from `#filePath`).
- Two test-fixture bugs were fixed during debugging (wrong string lengths), no parser changes needed.

Next: Phase 3 — `PeerWire` message codec, `Peer` (`NWConnection`), HTTP+UDP `Tracker`, sparse `Storage`, sequential `PiecePicker`, mock trackers + loopback seeder harness in `TorrentTestingSupport`.

## 2026-08-06 — Phase 3: wire protocol, trackers, storage, download engine (live + hermetic verified)

### Transport: BSD sockets, not Network.framework
- `NWConnection` (Network.framework) **does not reach `.ready` in this dev shell** — it depends on XPC to networkd/nehelper, which the opencode bash sandbox denies (python/nc/curl via BSD sockets work fine; a standalone NWConnection TCP/UDP test hung at `.preparing`). Rewrote the transport on raw BSD sockets (`BSD.swift`: `TCPSocket` with poll()-based connect timeout, `UDPSocket` with `SO_RCVTIMEO`, `TCPListener`). Same code works on iOS. This is environment-driven, not a "fake problem": the `torrent-cli` dev harness runs in this shell, so BSD is the only testable path; it also turned out simpler (no `UDPConnection`/task-group timeout dance).
- `PeerStream`: BSD TCP + a background reader thread feeding a lock-protected buffer; `read(exactly:)` suspends via continuation until enough bytes arrive.

### Engine (all in `TorrentCore`)
- `PeerWire` codec (length-prefixed framing, IDs 0-9 + extended 20), `Handshake`, BEP 3 semantics. Golden-bytes unit tests.
- `PeerSession` (per-connection state machine: handshake, interested, choke/unchoke, batched request pipeline, piece handling, basic seeding via `readVerifiedPiece`).
- `Tracker`: `HTTPTrackerClient` (URLSession, compact peers/peers6, interval, events) + `UDPTrackerClient` (BSD UDP, connect->announce, txn matching). `TrackerClientFactory` dispatches by scheme. CLI `tracker` command verified: explodie returns 78 seeders for BBB.
- `Storage` (actor): sparse multi-file writes via pwrite, piece->file slices across boundaries, SHA-1 verify (CryptoKit), verified-bitfield sidecar for resume, disk-space guard.
- `PiecePicker` (sequential) + `Torrent` actor: announce loop, peer fan-out (fire-and-forget `considerPeer`), block allocation via shared per-piece cursor, verify-on-complete, requeue on failure, `StatusBroadcast` fan-out, BSD `TCPListener` for inbound.
- `torrent-cli`: `add` (with `--dir`, `--stop-at`, `--peer host:port` injector, `--verbose`), `verify` (`PieceVerifier`), `tracker`.

### Two real bugs found & fixed
1. **Data-slice traps (SIGTRAP / hangs)**: `PeerMessage.decode` used `body.dropFirst()` (a `Data` slice with `startIndex == 1`) and indexed it 0-based (`.port`/`.extended` cases) and via `subdata(in:)` (`int32(at:)`) — both trap/misbehave on slices. Fixed by copying to fresh `Data(body.dropFirst())` in decode and making `int32(at:)` use `startIndex`-relative byte reads. This was the cause of the live-swarm "stall" and the test-suite signal-5 crash.
2. **Request-pipeline stall**: `refillPipeline` sent each request with an `await stream.send` (detached task per send) — 48 serialized sends kept the receive loop from draining the peer's flood → TCP backpressure stall. Fixed by batching all pending requests into one `Data` and one send.

### Verification
- **Hermetic single-file** (aria2c seeder, 2MB, 128 pieces): `ok=128 bad=0 missing=0` at ~2.1 MB/s.
- **Hermetic multi-file** (3 files, 153 pieces, files spanning piece boundaries): `ok=153 bad=0 missing=0`.
- **Live BBB swarm** (276MB, 1055 pieces): downloads at ~300-850 KB/s from 121 seeds; 44+ pieces verified during the window. `tracker.opentrackr.org:1337` UDP is flaky (intermittent timeouts); explodie.org is reliable.

### Known issue (polish, Phase 8)
- Live swarms include **poisoning peers** sending corrupt blocks; our dedup-keeps-first-block means a bad block wins over a later good one, leaving some pieces failing SHA-1 (requeued repeatedly). Fix: on piece verify failure, ban/blacklist the peers that supplied its blocks and redownload from the rest. Note the hermetic path is 100% clean, confirming storage/engine correctness.
- `--stop-at` overshoots (in-flight pipelines drain past the cap) — acceptable; also connects to our own public IP returned by trackers (self-connect noise, harmless).

Next: Phase 4 (multi-file resume/fast-resume validation, hermetic + live) — most machinery already exists.

## 2026-08-06 — Phase 3 gate passed: full live BBB download, all 1055 pieces verified

- **Live swarm success**: `torrent-cli add Fixtures/big-buck-bunny.torrent` downloaded the full 276MB multi-file torrent from the live swarm (~1 MB/s from ~75-122 seeds) and `verify` reported `ok=1055 bad=0 missing=0`. All three output files match their expected sizes exactly (mp4 276,134,947 B, srt 140 B, poster 310,380 B), and the srt content is correct. **This closes the Phase 3 gate.**
- **Announce cadence fix**: the announce loop was sleeping for the tracker's full `interval` (~1800s) after the first announce, so when initial peers dropped the pool starved for 30 min. Re-announce now caps between 60-90s, keeping the peer pool fresh.
- **Poisoning-peer defense**: on piece SHA-1 verify failure, the peers that supplied that piece's blocks are disconnected and banned, and the piece is requeued (with a 5-attempt cap). Reduces corruption and avoids infinite requeue loops.
- **Resume persistence**: verified-bitfield sidecar is now flushed periodically (on the 1s tick when dirty) and on stop, so a kill mid-download doesn't lose verified-piece state.
- **Clarification on `bad` pieces in earlier partial runs**: with `--stop-at`, the highest-indexed pieces are often mid-flight at stop; later writes make the file long enough that `verify` reads zero-filled holes for unwritten blocks → reported `bad`. These are *incomplete* pieces, not corruption. A full run has zero bad.

Next: Phase 4 (resume/fast-resume validation, hermetic + live) — machinery exists; add kill/relaunch resume test + bitfield round-trip unit test.

## 2026-08-06 — Phase 4: resume / fast-resume validated (hermetic)

- **Resume bug found & fixed**: `Storage.loadVerified` passed `data.dropFirst(4)` (a `Data` slice with `startIndex == 4`) to `Bitfield.from`, which indexes 0-based → failed to load, so relaunches re-downloaded everything. Fixed with `Bitfield.from(Data(data.dropFirst(4)), ...)`. (Audited all slice usages in the codebase; this was the last one — the others copy or index correctly.)
- **Bitfield round-trip unit tests** added (`BitfieldTests`): wire-format round-trip, MSB-first bit ordering, partial-byte padding. 21 tests total, all green.
- **Resume validated hermetically** with a 50MB / 800-piece torrent:
  - Sidecar is flushed periodically (1s tick when dirty) and on stop.
  - Test A: relaunch on a complete download loads the bitfield and finishes instantly (no re-download).
  - Test B: sidecar truncated to 400/800 bits, relaunch resumes from 50%, downloads the remainder, `Verify: ok=800 bad=0 missing=0`.
  - Live resume exercised implicitly during the full BBB run (sidecar saved mid-download).
- Note: local loopback seeding is so fast (52 MB/s) that `--stop-at` and SIGTERM don't reliably interrupt mid-download; the sidecar-truncation approach is the deterministic way to test resume.

Phase 3 gate (live BBB, 1055/1055) and Phase 4 gate (resume) both pass. Next: Phase 5 — ut_metadata (BEP 9/10) + magnet flow.

## 2026-08-06 — Phase 5: ut_metadata (BEP 9/10) + magnet flow — gate passed

- **`MetadataExchange`**: extended handshake (BEP 10) build/parse, ut_metadata (BEP 9) request/data message build/parse (`Bencode.decodeFirst` added to split the bencoded dict prefix from the raw chunk), and `MetadataFetcher` (connect, negotiate, request 16KiB metadata pieces, assemble, SHA-1-verify against the info hash).
- **`Metainfo` refactor**: added `init(infoDict:trackers:)` to build metainfo from a raw bencoded info dict (the magnet case), sharing parsing with `init(data:)`.
- **`MagnetBootstrapper`**: magnet -> announce to its trackers -> try peers for ut_metadata -> `Metainfo`. CLI `add` now accepts `magnet:` links.
- **Bugs found & fixed**:
  1. **BEP 9 id directionality**: the extended id is negotiated per-direction — peers send metadata to us with *our* advertised id (1), not theirs. Fixed the receive filter; requests still use their id.
  2. **`explodie` rejects `port=0`** announces ("Port can't be 0") -> bootstrap now announces port 6881.
- **Hermetic**: `add <magnet for 50MB torrent> --peer 127.0.0.1` fetched metadata from aria2 and downloaded 800/800, `ok=800 bad=0`.
- **Live BBB magnet**: `add magnet:?xt=urn:btih:dd8255...&tr=udp://explodie.org:6969&tr=udp://tracker.opentrackr.org:1337` fetched the info dict from the real swarm (2 chunks, 16384+4923 bytes), downloaded all 1055 pieces (~1.4 MB/s), `Verify: ok=1055 bad=0 missing=0`. All three files match expected sizes exactly.
- Unit tests: extended-handshake advertise/parse, ut_metadata request bytes, data-message parse (dict+chunk split), fixture info-dict 16KiB chunk/assemble + `Metainfo(infoDict:)` round-trip. 25 tests total, all green.

Next: Phase 6 — streaming (AVAssetResourceLoaderDelegate + priority window + moov-tail) and Player.

## 2026-08-06 — Phase 6: streaming — gate passed

- **TorrentCore streaming API** (`Torrent+Streaming.swift`): `fileName`/`fileSize` (nonisolated), `streamPriority(fileIndex:range:)` (adds the covering pieces to the picker's priority set so the player's window/moov tail download ahead of the sequential cursor), `streamingAvailability(fileIndex:offset:)` (contiguous verified run), `streamingRead(fileIndex:offset:length:)` (verified-byte reads via new `Storage.read(bytes:)`). `PiecePicker` gained a `priority` set served before sequential.
- **Streaming target** (`TorrentStreamSession.swift`): `TorrentResourceLoaderDelegate` (AVAssetResourceLoaderDelegate) serving a custom-scheme `AVURLAsset`. Provides contentInformation (type/length/byte-range), feeds verified bytes as they become available (200ms poll on the actor for the next verified run), prioritizes each requested range, handles `requestsAllDataToEndOfResource` (keeps the request open until the file completes), and finishes on cancellation. `TorrentStreamSession` owns the delegate (delegate must stay alive for AVURLAsset).
- **CLI `stream-test`**: downloads a partial file (`--seed-until`), starts a second torrent on the same dir (loads the verified bitfield, continues downloading), then loads `AVURLAsset` `.duration`/`.isPlayable` and reports. Unbuffered stdout + a 30s asset-load timeout.
- **Fixes during Phase 6**:
  1. Over-aggressive poisoning ban could disconnect good peers when one poison block corrupted a shared piece -> banning is now threshold-based (ban only peers with >=2 failed-piece incidents).
  2. `--stop-at` used received-byte count, which could stall just below the threshold -> now breaks on *verified* bytes.
- **Validation**: generated a real 3.5MB H.264/AAC test mp4 (ffmpeg, faststart), tracker-less torrent, aria2 seeder. `stream-test --seed-until 1MB` downloaded to 167/214 pieces (78%), then `ASSET: duration=30.0s playable=true` — **media loads and is playable before 100% download**.
- Note: live-swarm tests were getting entangled with flaky trackers/poison peers, so the streaming gate uses a tracker-less hermetic setup (only the injected seeder). 25 tests green; full package builds.

Next: Phase 7 — SwiftUI app (torrent list/detail/add/player) on the device.

## 2026-08-06 — Phase 7: SwiftUI app (built, deploy pending device)

- **`TorrentItem`** (@MainActor @Observable, Identifiable+Hashable): wraps a `Torrent` actor + `Metainfo`; subscribes to `statusBroadcast` and runs `torrent.run()` in a background task; `stop()`/`pauseResume()`. Stored `let` props marked `nonisolated` for Swift 6.
- **`TorrentStore`** (@MainActor @Observable): Documents-based persistence — `Documents/downloads` (data), `Documents/torrents` (`.torrent` copies). `restore()` reloads saved `.torrent` files on launch; `addMagnet` (bootstrap via `MagnetBootstrapper`), `addFile` (security-scoped `fileImporter`), `remove`. `Metainfo` gained `infoDict` + `torrentData()` to persist a resolved magnet as a `.torrent` (avoids re-bootstrapping on relaunch).
- **Views** (`Views.swift`): `ContentView` (torrent list w/ progress/speeds/peers, swipe-delete), `AddTorrentView` (magnet paste + `.torrent` file importer), `TorrentDetailView` (status + per-file rows with a play button for AVPlayer-streamable types), `PlayerView` (SwiftUI `VideoPlayer` fed by `TorrentStreamSession`). Minimal styling per project rules.
- **Fix during Phase 7**: `AVPlayerViewController` is absent from this macOS SDK (host `swift build`), so `PlayerView` uses cross-platform SwiftUI `VideoPlayer`. Also replaced iOS-only `fullScreenCover` with `sheet` for host-build compatibility.
- **Deploy**: `xtool dev run --network -u 00008130-001C4CA030A1401C` builds and packages successfully (`xtool/stupid_torrent_client.app`, bundle ID `com.stupidtech.stupid-torrent-client`, custom Info.plist keys merged, iOS 17). The network install hangs because **the device is currently offline** (`xtool devices` returns none) — deploy pending device availability/unlock. Everything compiles; 25 tests green.
- New public APIs on TorrentCore for the app: `Metainfo.infoDict`/`torrentData()`, `Data.hexString`, `Torrent.contentType(forFileNamed:)`, `Torrent.metainfo`/`statusBroadcast` made `nonisolated`.

## 2026-08-06 — Streaming + resume fixes (simulator validation)

### Streaming loader rewrite (`TorrentStreamSession.swift`)
The original loader fed the *entire* available run in one `respond(with:)` and held all-to-end requests open with a single pre-computed `end`, which broke on real AVPlayer request patterns. Rewrote `serve()` to handle the three request shapes:
- **All-to-end** (`requestsAllDataToEndOfResource`): keep the request open, feed capped 512KB chunks as pieces verify, until the file completes (progressive playback).
- **Bounded** (`requestedLength > 0`): feed exactly the requested range, then `finishLoading`.
- **Probe** (`requestedLength == 0`, not all-to-end): serve what's available, then `finishLoading` so AVPlayer re-requests (this is what the moov/duration probe needs).

Track the offset locally (follow `currentOffset` only if the player jumps ahead) so we never re-feed or over-feed.
- Regression found during validation: a `requestedLength == 0` non-all-to-end request was being held open with zero bytes served -> `finishLoading` -> "play button with slash" / asset load failure. Fixed by the probe case above.
- Verified in simulator: playback smooth with ~76s buffered ahead (CoreMedia log); `stream-test` reports `duration=30.0s playable=true`.

### Resume bug (real, the download kept restarting from 0)
`Torrent.completePiece` marked `picker.verified` but **never `storage.markVerified`**, so `saveVerified()` always wrote an all-zero bitfield -> the sidecar never persisted progress -> every relaunch re-downloaded. (My earlier Phase 4 "resume works" test was fooled by fast loopback re-downloads.) Fixed: `completePiece` is now `async` and calls `await storage.markVerified(piece)`. Verified: sidecar now persists 214/214 bits and relaunch resumes in 0.02s.

### App notes
- App target now sets `TorrentLog.verbose = true` (dev aid; remove before release if noisy).
- `xtool dev run --simulator` reinstalls appear to create a fresh data container each time, so repeated reinstalls reset the download; the app itself downloads and streams correctly once running.

## 2026-08-06 — App polish session (simulator UX + release prep)

- **Full BBB download completed in the app** (1055/1055 verified, mp4 276,134,947 B) — confirmed the engine runs the whole lifecycle in the simulator.
- **Root cause of "reinstall resets the download"**: it does *not* — iOS migrates the app's data container on update (verified: `.torrent`, mp4, and sidecar all survive; only the container UUID changes). The perceived resets were the (now-fixed) sidecar bug where `saveVerified` always wrote 0 bits, so every relaunch re-downloaded.
- **App title**: `CFBundleDisplayName` set to "stupid torrent" in the custom `Info.plist`.
- **Audio session**: `PlayerView` configures `AVAudioSession` to `.playback` (mode `.moviePlayback`) — fixes the muted/unresponsive volume control (iOS defaults to `.soloAmbient`).
- **Picture-in-Picture**: iOS player switched to `AVPlayerViewController` (guarded by `#if os(iOS)`; macOS host build keeps `VideoPlayer` since `AVPlayerViewController` is absent from this macOS SDK). `allowsPictureInPicturePlayback = true`; relies on the existing `audio` background mode.
- **Player presentation**: fullscreen on iOS (`.fullScreenCover`), sheet on macOS.
- **File rows (detail view)**: only streamable files get a play icon; the whole row is a play button (no greyed-out icon on unplayable files).
- **Completed torrents**: list row and detail "Status" section hide progress/stats when `status.isComplete`; only the name (list) and Files (detail) remain.
- **Dev aid**: app sets `TorrentLog.verbose = true` (remove for release if noisy).

## 2026-08-06 — Repo released + debugging skill

- **Published** to GitHub as `stephancill/stupid-torrent` (public); added `README.md` + MIT `LICENSE`.
- **Added `skills/stupid-torrent-debug/`** — a repo-local opencode skill capturing this session's debugging knowledge: simulator workflow (preferred UDID, install/launch/log/screenshot), checking app state (data container, `.verified` sidecar bit counts via `scripts/check_app_state.sh`), `torrent-cli` commands, hermetic seeding with aria2 (tracker-less torrents, seeding flags), live-swarm tips (BBB hash, flaky opentrackr, poison-peers), and the gotchas to not "fix" (BSD sockets, Data-slice traps, `#if os(iOS)` AVKit).

## Earlier entries (2026-08-06 – 2026-08-08)

### 2026-08-08 — Fix: MKV streaming via loopback HTTP server (VLC MediaKit)

MKV streaming still showed 0:00 / wouldn't play even with fully-verified data and after the SIGPIPE fix. Isolated the cause by testing VLC against a **real file path** (played perfectly: `dur=60023ms`, position advanced) vs `VLCMedia(initWithStream:)` (stalled at `dur=0`) — proving the problem was the stream API, not the engine or the codec.

**Root cause**: VLCKit's `open_cb` for `VLCMedia(initWithStream:)` reports the stream size as `UINT64_MAX` (unknown). VLC's Matroska demuxer needs a known size to build the seek table / compute duration; with an unknown-size input it reads to the prefetch EOF and stalls at 0:00 (also explains why the tiny 348 KB gate-0 `test.mkv` "worked" — it fit in one read).

**Fix** (`Streaming`): new `TorrentHTTPServer` — a loopback HTTP/1.1 server over the existing BSD sockets that serves verified bytes with a real `Content-Length`, `Accept-Ranges: bytes`, byte-range support (`206`/`Content-Range`, suffix + open-ended ranges, `416` with `Content-Range: bytes */<size>`), and keep-alive. Requested ranges are prioritized in the picker and responses block until verified (progressive serve). `MKVStreamSession` now points `VLCMedia` at `http://127.0.0.1:<port>/<file>` instead of `initWithStream`.

Key details learned while debugging:
- VLC's HTTP input seeks to exact EOF (`bytes=<size>-`) to probe size; it accepts `416`, so return `Content-Range: bytes */<size>`.
- VLC's h1conn logs `connection failed` when `Connection: close` is sent on ranged responses — keep the connection alive (no `Connection: close`; loop serving requests on the socket).
- Serving the whole file as a single 200 made VLC's prefetch hit EOF and stop; bounded the initial whole-file request to a 2 MB 206 lookahead so VLC issues range requests for the rest (mirrors the loader/stream lookahead).
- VLCMediaPlayer's `VLCMediaPlayerTimeChanged`/`StateChanged` notifications don't reliably fire in this VLCKit build — `MKVStreamSession` now polls the player (250 ms) for position/duration/state instead of relying on notifications.

**Verification**: `TorrentHTTPServerTests` (8) — HEAD length, full 200, 206 byte-range, open-ended, suffix, 416, progressive-serve, prioritize-follows-client. Simulator smoke test: `http://127.0.0.1` server, VLC parsed the MKV (`Duration=60023`), started h264/aac decoders, `Received first picture`, and **position advanced** 89 ms → 11325 ms over 12 s (polled from the player). A follow-up visual check on the iOS 26.3 simulator confirmed that the rendered test pattern and timeline advance on screen; screenshots six seconds apart changed 31,029 pixels. The earlier static screenshots did not indicate a VLC drawable failure.

### 2026-08-08 — Fix: app crashed with SIGPIPE during streaming + active download

The MKV player crashed while waiting to stream a partially-downloaded file (Backrooms QxR `749c6111…`): the app died ~100 s after opening the player. Simulator repro (auto-open the player on the partial torrent) reproduced it — `launchd_sim` reported `exited due to SIGPIPE | sent by stupid_torrent_client`.

**Root cause**: the engine's BSD sockets (`BSD.swift`) never suppress SIGPIPE. When a peer disconnects mid-download and an in-flight `write()`/`send()` lands on the closed socket, Darwin raises SIGPIPE, which by default terminates the process. The engine already throws `SocketError.write(errno)` on EPIPE (peer dropped) — the missing piece was suppressing the signal so the write returns EPIPE instead of killing the app. It surfaced now because streaming keeps the download (and its writes to flaky swarm peers) running under the player.

**Fix** (`BSD.swift`): `BSD.setNoSigPipe(fd)` sets `SO_NOSIGPIPE`, applied at every socket creation point — `TCPSocket.init()`, `TCPSocket.init(fd:)` (covers inbound accepted sockets via `PeerStream`), and `UDPSocket.init()`. With it, writes to a closed peer return EPIPE and the existing peer-drop handling applies.

**Verification**: new `NoSigPipeTests.writeToClosedPeerThrowsInsteadOfSigPipe` — writes to a socket whose peer closed repeatedly until the RST surfaces; asserts a throw. **Without** `setNoSigPipe` this test kills the test runner (output truncates exactly where SIGPIPE fires) — confirming it reproduces the crash; with the fix it passes. Full suite 63 tests green. The app then ran 180 s in the simulator with the QxR player open and no crash (the swarm had dried up, so the write path wasn't heavily exercised there — the hermetic test is the deterministic gate). Deployed to the iPhone; launch there waits for the phone to be unlocked.



Backrooms QxR (`749c6111…`, 8 MiB pieces, 571 pieces, single 4.78 GB mkv) in the simulator downloaded at several MB/s (file grew) while verified stuck at ~1 piece — every piece that did verify had first logged a **20 s stall + requeue**. Root cause vs the log:

- `pieceBlockCursor` allocates a piece's blocks once, to whichever peers refill first. When the cursor exhausts (all 512 blocks handed out) but the peers holding the tail blocks never deliver them, `nextBlock(in:)` returned `nil` — the missing blocks were **never re-requested** until the 20 s stall timer (or a peer drop) reset the cursor. On a churny swarm every piece paid a dead 20 s wait, so the data rate (~7 MB/s at peak) never became verified pieces (~1 per 40-60 s).
- The 8 MiB piece length made this severe: 512 blocks per piece meant many peers' pipelines could exhaust a piece's allocation while the tail sat undelivered.

**Fix** (`Torrent.nextBlock(in:)`): when a piece's cursor is exhausted but it still has missing blocks, return the *next missing block* (endgame-style, mirroring webtorrent's duplicate tail requests) instead of `nil`, so a near-complete piece finishes in one round-trip. `PeerSession.refillPipeline` gained a guard to skip a block already in that peer's outstanding set (otherwise `nextBlockRequest` keeps returning the same missing block and the fill loop spins forever).

**Verification**: 62 tests green. Redeployed to the simulator: with the fix, zero `stalled` lines and pieces verify continuously (`piece 71…74` ~15 s apart at the swarm's ~530 KB/s — verification now tracks the real delivery rate instead of losing 20 s per piece). Note the sidecar's stale low pieces (bits set from a prior deleted file) still produce sparse/zero data at the file head; a full verify/resume from a clean bitfield is unaffected.

### 2026-08-08 — MKV streaming via embedded MobileVLCKit (iOS-only)

The documented mkv limitation (implementation-notes line 423) is now closed for MKV/MKA: Matroska files stream through VLCKit instead of AVPlayer. Full detail in `docs/mkv-streaming.md`; this entry records what landed and why.

**Decision**: embed **MobileVLCKit 3.7.2** (LGPL, static XCFramework in gitignored `Vendor/`, 225 MB after stripping dSYMs) for MKV playback rather than writing a Matroska demux + fMP4 remux from scratch. VLCKit accepts the motivating file directly (HEVC Main 10 + E-AC-3 Atmos + embedded SRT). Tradeoffs accepted: app size, LGPL attribution, custom player controls (no AVPlayerViewController/PiP for MKV). macOS never links it — the platform-conditional dependency keeps `swift build`/`swift test`/`torrent-cli` VLC-free.

**Packaging (gate 0, passed)**:
- `Package.swift`: `.binaryTarget(name: "MobileVLCKit", path: "Vendor/MobileVLCKit.xcframework")` + new `VLCBridge` target (iOS-only dep on the binary; declares the podspec system frameworks/libraries: QuartzCore/CoreText/AVFoundation/Security/CFNetwork/AudioToolbox/OpenGLES/CoreGraphics/VideoToolbox/CoreMedia + c++/xml2/z/bz2/iconv). `stupid_torrent_client` depends on `VLCBridge` only under `.when(platforms: [.iOS])`.
- xtool simulator build embeds `MobileVLCKit.framework` into `App.app/Frameworks` and links via `@rpath`; app launches with the framework loaded. macOS host `swift build`/`swift test` unaffected.
- Repack step: official VideoLAN CocoaPods tarball (`MobileVLCKit-3.7.2-…tar.xz`), extract the `.xcframework` + `COPYING.txt` into `Vendor/`, delete `dSYMs/`. `Vendor/` is gitignored; a setup step must repopulate it.

**Stream plumbing (`Streaming`)**:
- New `TorrentStreamSource` protocol (fileLength/availability/read/prioritize) + `TorrentStreamSourceAdapter` forwarding to the `Torrent` actor's streaming APIs.
- New `TorrentSeekableInputStream`: an `NSInputStream` for libVLC's callback bridge (`VLCMedia.initWithStream`). Reads **block until verified bytes exist** (a premature 0 would look like EOF to libVLC); seeks via `NSStreamFileCurrentOffsetKey`; a background feed task pulls verified bytes into a capped 2 MB buffer, prioritizing a 2 MB lookahead window per read (the picker's jump classification handles seek targets automatically).
- Swift 6 concurrency notes: `NSCondition` lock/unlock is banned in async contexts, so locked sections live in sync helper methods; and `Task { await self.… }` from an `InputStream` subclass trips the sending check (the `Stream` base isn't Sendable), so all mutable state lives in a separate `@unchecked Sendable` box (`TorrentStreamBuffer`) the feed task captures instead of the stream itself. Two real bugs found by the tests: the feed loop used the consumer's cursor as its fetch cursor (re-appending the same range → unbounded buffer), and it broke at `fetchOffset >= fileLength` even before the consumer drained (a backward seek then starved). Fixed with a dedicated fetch cursor (`fileOffset + buffer.count`) and an EOF condition gated on the consumer actually reaching the end.

**VLCBridge (iOS-only target)**:
- `MKVStreamSession` (@MainActor @ObservableObject): owns the stream + `VLCMedia` + `VLCMediaPlayer`; applies a tail-jump priority (Cues index, analogous to moov-tail) at init; exposes state/duration/position/seekable + audio/subtitle track lists; `attach(drawable:)`, `seek(toMs:)`, `selectAudioTrack`/`selectSubtitleTrack`, `teardown()` (stops player + closes stream).
- `MKVPlayerView`: SwiftUI fullscreen player with a plain-`UIView` drawable, black background, loading/failed states, play/pause + seek slider, and audio/subtitle pickers. Reuses the existing `.playback`/`.moviePlayback` audio session.

**App routing (`TorrentCore` + `Views.swift`)**:
- `Torrent.playbackKind(forFileNamed:)` — `.avPlayer` (existing whitelist), `.vlc` (mkv/mka), `.none` — drives the file rows and the player dispatch. `.vlc` rows open `MKVPlayerView` via the existing `.fullScreenCover`; on macOS `.vlc` is treated as `.none` (no VLCKit). `contentType(forFileNamed:)` unchanged for the AVPlayer loader.

**Verification**:
- 8 new `SeekableInputStreamTests` against a fake source; 61 tests green (macOS host).
- Gate-0 render test (temporary env-gated smoke path, removed after passing): generated 10 s H.264/AAC MKV played fully — stream served the whole file, VLC `playing=true seekable=true`, test pattern frames advanced between screenshots.
- Real Backrooms MKV: HEVC Main 10 + E-AC-3 + SRT decodes and renders (screenshots show real video content); playback paces to the download — with 0 live peers it buffers rather than erroring.
- iOS simulator build embeds the framework; `strings` on the final app binary shows no leftover smoke code.

**Known limitations / follow-ups**: MKV PiP (VLCKit has no native PiP API), webm/avi/AV1-in-MKV still unplayable, seeks beyond the downloaded frontier wait for the jump range to verify. LGPL obligations: `Vendor/COPYING.txt` shipped, end-user attribution still to add to the About/acknowledgements UI before release.

### 2026-08-06 — Streaming fix: moov-tail playback for non-faststart MP4s (Sintel)

Added Sintel (`08ada5a7...`) as a second torrent in the sim. Its `Sintel.mp4` is a **non-faststart MP4** (ftyp + mdat only; `moov` at the very end). AVPlayer could not play it while downloading — only after the file completed.

**Root cause**: the loader called `streamPriority(offset..<fileLength)` for *every* request, including AVPlayer's all-to-end progressive request. That flooded the whole file into the picker's priority set; since `PiecePicker.nextPiece()` served priority pieces in ascending index order, the tail `moov` piece downloaded *last*, so playback could not begin until ~100%.

**Fix** (mirrors webtorrent's `file.select(range, priority)`):
- `PiecePicker.priority` is now `[Int: Int]` (piece -> level). `nextPiece()` serves highest level first, then lowest index within a level, then the sequential cursor.
- `Torrent.streamPriority` assigns level 10 ("jump") to ranges well ahead of the sequential cursor (moov tail, seek targets), level 0 to the current window.
- The loader prioritizes bounded requests' exact range, and for all-to-end requests only a 2 MB lookahead window — never the whole file.

**Verification**: hermetic repro with a generated non-faststart mp4 (ffmpeg, moov after mdat) + aria2 seeder throttled to 30 KB/s. Before: `asset load ... timed out` with the moov piece never prioritized. After: `piece 12 verified (2/13)` — the moov piece downloads second — then `duration=30.0s playable=true` at ~15% download. Faststart regression still playable at 1/13. Added 4 `PiecePickerTests` (levels jump, window order, verify-removes-priority, level fallthrough). 29 tests green.

### 2026-08-06 — Seeking support (streaming jumps + sequential frontier follows playhead)

AVPlayer seeking in the app stalled at the target once the buffered jump window drained: the seek target was not treated as a jump, and the in-order download never followed the playhead.

**Root causes found via `stream-play --seek-to` + loader/picker tracing:**
1. The picker cursor starts at 0 even when the resume bitfield already has pieces 0..n verified, so the initial streaming window was misclassified as a jump (`2 > 0`), pinned at priority 10 forever (max-level), and drained before the real seek target.
2. The old jump threshold (`> cursor + 4`) missed a seek only a few pieces ahead of the frontier.

**Fix:**
- `setPriority` now keeps the *max* level (a window request can't downgrade a jump) and skips verified pieces.
- `streamPriority` classifies a range as a **jump** (level 10 + moves the sequential cursor to the target) when its start piece is ahead of the *sequential progress* (first unverified piece from 0), not the allocation cursor. The streaming window tracks the playhead and stays at/below progress, so it is correctly a low-priority lookahead; a seek or the moov tail is ahead of progress and jumps.

**Verification (hermetic, aria2 seeder):**
- 30 s faststart file, `--seed-until 524288`, seek to 25 s: before, `SEEK FAIL` (playhead stuck at 26.9 s); after, `SEEK OK` — playhead resumes and reaches 30.0 s, `13/13` verified.
- 120 s faststart file (51 pieces), seek to 60 s mid-file: playhead jumps to 60 s and advances 1 s/s to 94.9 s with no stall, verified climbing 10 → 50 as the in-order stream resumes from the seek position.
- Moov-at-end regression still passes (`stream-test` playable at 1/13 pieces).
- Added 2 `PiecePickerTests` (max-level retention, verified-skip). 31 tests green.

### 2026-08-06 — Show complete/restored state immediately (skip "starting…")

Completed torrents flashed "starting…" on launch because `item.status` stayed `nil` until `Torrent.run()` loaded the resume sidecar and published the first status. For a torrent that is already complete (or partially downloaded), the verified state is known before the engine starts — it's in the `.verified` sidecar.

**Changes:**
- `Storage.loadVerifiedCount(directory:infoHash:pieceCount:)` — public static, reads the resume sidecar synchronously and returns the verified piece count.
- `TorrentStatus` gained a public `init` (was internal; the app builds initial snapshots).
- `TorrentStore.add` reads the sidecar count and passes it to `TorrentItem`; `TorrentItem` seeds its initial `status` from it — `.seeding` when complete, else `.downloading` at the resumed progress — so the row never shows "starting…" for a torrent with existing data.
- `TorrentRow` marks complete torrents with a `checkmark.circle.fill` + "Complete" caption (previously a complete row showed only the name).

**Verification**: 32 tests green (added `StorageTests.loadVerifiedCountReadsSidecar`). Simulator: both BBB (1055/1055) and Sintel (987/987) restore and display as complete immediately.

### 2026-08-06 — Persist completed state the moment it's reached

A torrent that finished downloading could briefly linger in the Downloading section / reappear as downloading after a relaunch: the resume sidecar was only saved on the 1s ticker or at the very end of `run()` — *after* the two slow tracker announces (`completed` + `stopped`). Killing the app in that window lost the completed state.

**Fix** (`Torrent.swift`):
- `completePiece` now saves the verified sidecar immediately when the last piece makes the torrent `allSet` (persisting completion the instant it's reached), instead of waiting for the end-of-`run()` save.
- `run()` reordered to `saveVerified()` right after the download loop breaks, before `disconnectAllPeers()` and the tracker announces.

Verified end-to-end in the simulator with a local mock HTTP tracker + aria2 seeder: the app announced, downloaded 10/10, and the sidecar read 10/10 at completion. UI status sequence observed via temporary logging was already correct (`downloading 9/10 → seeding 10/10` — the section move was instant); this change makes the completed state durable.

### 2026-08-06 — Root cause: completed torrents flashed into Downloading on open

Still not showing as completed on reopen. Root cause found by logging every status the UI received on launch:

`Torrent.init` created the `StatusBroadcast` with an initial `currentValue` of `.downloading 0/N`. The app's `TorrentItem.statusTask` subscribes on `start()` and `StatusBroadcast.subscribe()` replays that initial value, **overwriting the app's correct `.seeding` INIT status** — so every restored torrent appeared in the Downloading section at 0% until `run()` loaded the bitfield and published `.seeding`.

**Fix** (`Torrent.swift`): seed the broadcast with the restored state — `Torrent.init` synchronously reads the resume sidecar via `Storage.loadVerifiedCount` and sets the initial `currentValue` to `.seeding` (complete) or `.downloading` at the resumed progress. Now the subscribe replay matches the app's INIT status, so completed torrents stay in the Completed section from the moment the UI first renders.

Verified: after the fix, the statuses received by the UI on reopen are `seeding N/N` only — the `downloading 0/N` flash is gone.

### 2026-08-06 — Torrent list, file detail, and player polish

- Split the torrent list into Downloading and Completed sections; Completed is expanded by default and uses a Mail-style trailing disclosure chevron with a smooth in-place rotation.
- Added persisted torrent-added dates and compact relative timestamps, a pie progress indicator, and an immediate completed-state checkmark.
- Sorted detail files largest-first while retaining their original playback indexes, and aligned file-row separators consistently.
- Added a native loading spinner to AVPlayer's content overlay until initial playback starts or loading fails.
- Rebuilt and exercised each UI revision in the `NoFeedSocial iOS 26.3` simulator.

### 2026-08-06 — DHT (BEP 5) peer discovery + magnet bootstrap robustness

**Why**: `torrent-cli add <magnet>` was timing out on the Odyssey UIndex TELESYNC release while WebTorrent resolved it instantly. Diagnosis (verified with independent Python probes): the trackers are fine and the swarm is huge (~8k seeders reported), but the tracker-returned peer pool is ~99% NAT'd/unreachable, and of the few reachable peers, most are leechers advertising `ut_metadata` with no data, or they close our plaintext connection (`write(9)` EBADF = accept-then-close). WebTorrent works because it discovers peers over **DHT (BEP 5)** — live peers *announced for that infohash* — plus WebRTC/µTP/MSE, all of which were deferred in planning.md.

**Changes**:
- New `Sources/TorrentCore/KRPC.swift`: BEP 5 KRPC wire codec (ping/find_node/get_peers/announce_peer query + response/error), compact node + compact peer encode/parse, over the existing `Bencode` module.
- New `Sources/TorrentCore/RoutingTable.swift`: k-bucket table keyed by XOR common-prefix length; `closest(to:count:)` via lexicographic XOR compare; full-bucket evicts least-recently-seen.
- New `Sources/TorrentCore/DHTClient.swift`: UDP socket, transaction-matched pending queries with timeouts, parallel bootstrap from router nodes, iterative `get_peers` closest-node lookup returning `[PeerAddress]`, and a **persisted node cache** (`~/Library/Caches/stupid-torrent-dht.nodes`, mirrors bittorrent-dht's disk persistence) so repeat lookups start from a warm table.
- `MetadataExchange.swift` (`MagnetBootstrapper`): discovery now runs DHT lookup and tracker announces **concurrently**; DHT peers are swept for metadata *first* (they're live/announced), then tracker rounds. Candidate sweep keeps DHT order (no Set shuffle), reduced concurrency 30→12 (peers close under connection hammering), and retries a `closed`/`write(9)` peer once (fresh connection to a live peer usually works).
- `MetadataFetcher.fetch` timeouts reduced 15s→8s metadata / 5s→4s connect so dead peers cycle fast.
- `PeerStream.connect(timeout:)`: configurable connect timeout (default 10s preserved).
- `Torrent.swift`: new `dhtLoop()` task that periodically queries DHT for fresh peers (runs alongside `announceLoop`), feeding them into `considerPeer`.
- `torrent-cli add`: uses `MagnetBootstrapper.metainfoAndPeer` — returns the metadata-serving peer and injects it straight into the download — and **saves the resolved magnet as a `.torrent`** in the download dir so later runs skip bootstrapping.
- Added `DHTTests` (KRPC round-trips, compact node, routing table XOR closeness). 38 tests green.

**Verification**:
- Isolated `MetadataFetcher` harness fetches Odyssey metadata from a live DHT peer in ~1s.
- Standalone DHT harness: warm-cache lookup returns 100–488 peers for the Odyssey infohash; cold bootstrap populates 100+ nodes via `dht.transmissionbt.com` (router.bittorrent.com/utorrent.com are filtered from this network — added fallback nodes).
- End-to-end `torrent-cli add <Odyssey magnet>`: with the warm cache + DHT-first sweep + retry, metadata resolves in ~90s (was: never), the `.torrent` is saved, and the download starts (peers unchoke; data transfer is limited by the swarm's near-total lack of usable seeders, not by the client).

**Note**: this pulls DHT (BEP 5) out of the deferred list (planning.md line 10/134). MSE/PE encryption, µTP, WebRTC, and web seeds remain deferred — they are why some reachable peers still close our plaintext TCP connection.

### 2026-08-06 — MSE/PE protocol encryption (BEP 10)

**Why**: some reachable peers close our plaintext TCP connection the moment we send a handshake (`write(9)` EBADF / `read(54)` after connect) — they require protocol encryption. WebTorrent reaches them because it speaks MSE/PE; we couldn't. This was the last big transport gap for real-world swarm reachability.

**Changes**:
- New `Sources/TorrentCore/BigUInt.swift`: dependency-free 768-bit big integer with Montgomery multiplication for modular exponentiation (verified against Python's `pow` for public keys, shared secrets, and 2^(2^k) squarings).
- New `Sources/TorrentCore/DH.swift`: Diffie-Hellman over the BEP 10 768-bit MODP prime, random 160-bit private keys, 96-byte big-endian public keys, shared-secret derivation.
- New `Sources/TorrentCore/RC4.swift`: RC4 stream cipher (KSA + PRGA) with the 1024-byte keystream drop BEP 10 requires (verified against Python).
- New `Sources/TorrentCore/MSEHandshake.swift`: full MSE/PE handshake state machine — initiator (outgoing) and responder (incoming): DH exchange, `req1`/`req2`/`req3` sync + XOR'd info-hash recovery, VC verification, crypto provide/select (plaintext 0x01 + RC4 0x02), padding, and install of the payload encrypt/decrypt ciphers. Plaintext fallback when a peer answers with a bare handshake.
- `PeerStream.swift`: `enableEncryption(encrypt:decrypt:)` installs stream transforms (sends encrypted, received bytes decrypted before buffering, already-buffered bytes re-decrypted); `readUntil(pattern:maxBytes:)` for MSE sync, `unread(_:)` for plaintext-fallback detection.
- `PeerSession.swift`: runs the MSE handshake before the BitTorrent handshake in `performHandshake` (both initiator and responder paths); enables the extension bit on our handshake now that extended messaging is supported.
- Added `MSETests`: RC4 round-trip + Python-reference first-byte check, DH public key + shared secret against Python values. 42 tests green.

**Verification (independent Python MSE reference implementation over loopback)**:
- Swift initiator → Python responder: method=rc4, encrypted payload round-trip (`hello-payload` → `server-reply!`), select=2/RC4.
- Python initiator → Swift responder: method=rc4, `hello-from-py` received, `swift-reply!!` returned.
- Live swarm: `torrent-cli add <Odyssey magnet>` now completes MSE handshakes with peers (previously plaintext-only), and the download starts; data transfer remains limited by the swarm's near-total lack of usable seeders, not by the client.

**Note**: this pulls MSE/PE (BEP 10) out of the deferred list (planning.md line 10/134). µTP (BEP 29), WebRTC, and web seeds remain deferred.

### 2026-08-06 — Simulator diagnosis + block-request diagnostics

- Deployed to the `NoFeedSocial iOS 26.3` simulator. Debugged "struggling to find peers" on The Odyssey: MSE/PE now connects to RC4 peers and DHT finds 100+ peers, but data stalled at 0 pieces.
- **Root cause investigation**: added verbose diagnostics to `refillPipeline` (`PeerSession`) and `nextBlockRequest` (`Torrent`) logging whether we request blocks and the picker state. Confirmed the engine's data path works end-to-end (BBB downloads to 1055/1055 on the same simulator); the Odyssey stall is swarm quality (peers unchoke but send 0 bytes), plus WebTorrent's active session held the good peers' per-IP slots.
- Committed the diagnostics as `b8274e7` (verbose-only, off by default).

### 2026-08-06 — µTP (BEP 29) work-in-progress → handed off

- Began implementing µTP transport so we can reach µTP-only peers (WebTorrent's remaining advantage on the Odyssey swarm). **In progress, not committed** — see `docs/utp-handover.md` for full details, references, known bugs, and the interop test setup against `utp-native` (libutp).
- Files (uncommitted): `UTP.swift` (wire codec), `UTPConnection.swift` (per-connection state machine), `UTPTransport.swift` (UDP demux + retransmit ticker), and a `UDPSocket.receiveFrom` addition.
- Known blocker: `UTPTransport` receive loop runs on a raw `Thread` but its handlers are actor-isolated, so inbound packets aren't processed (the Node libutp server received our SYN, proving the codec + SYN are correct). Fix is to run the receive loop as a detached `Task`.

### 2026-08-07 — µTP (BEP 29) transport landed (handover completed, end-to-end verified)

Completed the uncommitted µTP work from `docs/utp-handover.md` and landed it. The engine now reaches µTP-only peers (WebTorrent's remaining advantage on swarms like The Odyssey) in addition to TCP+MSE.

**Files**: `UTP.swift` (codec), `UTPConnection.swift` (per-connection actor), `UTPTransport.swift` (shared UDP demux + ticker), `UTPStream.swift` (new, `PeerTransport` adapter), plus `UDPSocket.bind(port:)`/`receiveFrom` in `BSD.swift`.

**Bugs fixed** (all against libutp `utp_internal.cpp`):
1. **Receive loop never ran** (the handover blocker): `UTPTransport.start()` used a raw `Thread` calling actor-isolated `receiveLoop()`. Now a detached `Task` runs a `nonisolated` loop that does the blocking `socket.receiveFrom` off the actor and hops in via `await handleIncoming(...)`.
2. **Stale acks** (found via interop): `ackNr` was never advanced when delivering in-order data, so our acks stayed at `seq-1` and libutp peers retransmitted packet 1 forever (multi-packet echo hung). `deliverData` now sets `ackNr = nextRecvSeq &- 1` after each in-order delivery/drain.
3. **`nextRecvSeq` not seeded from the handshake**: responder now sets `nextRecvSeq = SYN.seq + 1`; initiator sets `nextRecvSeq = SYNACK.seq` on connection. Previously random, so the first DATA was misclassified as out-of-order and buffered/dropped.
4. **SYN consumes a sequence number**: initiator's first DATA is now `SYN.seq + 1` (libutp `utp_connect`), matching the responder's expected window.
5. **Codec extension chain**: the extension-bits header's "next type" byte now names the following SACK extension; SACK parsing maps bit i to `ack + (i+2)` (bit 0 = the hole at `ack+1`), per libutp `send_ack`/`selective_ack`.
6. **Cleaned dead members**: removed `flush()`/`nudge()` overlap (now `flushData` = send-unsent, `nudge` = RTO retransmit + pending ack), unused `markConnected`, `readBytesAvailable`, and the `packetSource` remnants.

**Integration** (`PeerSession`/`Torrent`):
- `PeerTransport` protocol (send/read(exactly:)/close) lets `PeerSession` run over TCP (`PeerStream`) or µTP (`UTPStream`). µTP sessions do a plaintext BT handshake (µTP is its own transport; MSE stays TCP-only), with a bounded handshake budget so a stalled µTP session falls back to TCP.
- Outbound: µTP first (4 s SYN budget — mirrors webtorrent's "if the utp connection fails, replace with a tcp connection"), TCP fallback.
- Inbound: the shared UDP socket binds the announced listen port (falling back to outbound-only if the bind fails) and accepts µTP connections as plaintext PeerSessions.

**Verification**:
- **Interop vs libutp (`utp-native`) over loopback, both directions**: Swift initiator → libutp responder (17 B and 5000 B multi-packet echo both pass), and libutp initiator → Swift responder (echo passes). The 5000 B case caught bug #2.
- **Unit tests**: 7 new `UTPTests` (codec round-trip incl. SACK + extension-bits chains, 16-bit seq wrap, `receiveFrom` address byte order, Swift↔Swift loopback handshake+echo, responder connection-id scheme). 49 tests total, all green.
- **Live Odyssey magnet** (`torrent-cli add <48aeb057… magnet> --verbose`): metadata fetched, 9 real µTP connections to swarm peers (BT handshakes completed over µTP, e.g. 191.243.36.164, 181.91.87.192, 78.26.50.47), 152 µTP SYN timeouts fell back to TCP (one TCP peer seeded the download), 11 pieces verified. Download pace is limited by the swarm's near-total lack of usable seeders, not the transport.

**Notes**: the handover's `utp-echo`/`utp-listen` CLI commands and `third-party/utp-echo-server.js`/`utp-echo-client.js` (gitignored) remain as repeatable interop harnesses. planning.md updated: µTP moved out of the deferred list.

### 2026-08-07 — Magnet resolution: MSE for the metadata fetch

Follow-up from a simulator session where a freshly-added magnet took ~7 min to resolve (and looked stuck, sweeping hundreds of dead peers). Two causes: the app's DHT node cache was reset by a reinstall (cold discovery), and `MetadataFetcher` only spoke plaintext — peers that require MSE close plaintext metadata connections (`write(9)`/`connect(61)` floods in the log).

**Change** (`MetadataExchange.swift`): `MetadataFetcher.fetch` now runs the MSE/PE initiator handshake (`MSEHandshake.performAsInitiator`) before the BitTorrent handshake, with the existing `plaintextFallback` path — exactly mirroring what `PeerSession` already does for the data path. The BT handshake + extended handshake + ut_metadata requests are then encrypted when the peer supports it.

**Verification**:
- Live CLI `add <Odyssey magnet>`: `metadata: MSE handshake ok (method rc4|plaintext)` on many peers; the 14.5 KB info dict resolved as one chunk and the `.torrent` saved at ~50 s; download then started.
- Full suite still green (49 tests).
- Deployed to the simulator; the previously-stalled Odyssey download resumed and ran 21 MB → 312 MB (2 → 29/712 pieces) before the swarm's seeders dropped again (swarm quality, not the client).

### 2026-08-07 — DHT continuation-leak fix (transaction-id collision)

A `SWIFT TASK CONTINUATION MISUSE: query(_:to:) leaked its continuation` appeared in the simulator log during swarm churn. Root cause: `DHTClient.randomTransactionID()` returned only **2 bytes** (16 bits), and `addPending` did `pending[hex] = ...`, silently overwriting an earlier pending query on a txn collision. The overwritten query's continuation was orphaned and never resumed — under sustained query load (3 torrents × dhtLoop + bootstraps) collisions are guaranteed within an hour (birthday bound), leaking suspended `lookup`/bootstrap tasks that can hang future magnet bootstraps.

**Fix** (`DHTClient.swift`): transaction ids are now **4 bytes**, and `query` re-rolls the id if the hex is already pending (`pendingContains`), so every registered continuation is guaranteed exactly-once resume. Full suite green (49 tests); redeployed to the simulator.

### 2026-08-07 — Odyssey swarm investigation + peer-cycling tuning

User reported the Odyssey magnet download not progressing while WebTorrent succeeded. Full diagnosis:

- **The client works**: pointed directly at a reachable seeder (`torrent-cli add <Odyssey.torrent> --peer 46.164.54.202:52123`), the CLI downloaded at 620-720 KB/s and verified 3/712 pieces in 80 s (512/512 blocks each, clean SHA-1). Piece assembly/verify is correct.
- **The swarm is the bottleneck**: trackers report ~7k seeds but ~all are NAT'd/unreachable or leechers that handshake/unchoke and send 0 bytes. Reachable seeders come and go (the app's 21 → 312 MB burst was one such window).
- **WebTorrent's edge is parallelism**: a side-by-side run showed WebTorrent pulling ~0.6-1.6 MB/s from ~10 serving peers via `utpOutgoing` wires (default `secure:1` = MSE over µTP, but `secure:0` plaintext also worked — so encryption over µTP is NOT required). Our client reached the same peers (46.164.54.202:52123 in both) but with far fewer concurrent connections, so it caught fewer seeder windows. No PEX events observed in WebTorrent's run.

**Tuning** (`Torrent.swift`): µTP SYN timeout 4 s → 2 s, TCP connect timeout 10 s → 5 s, µTP handshake budget 10 s → 6 s, `maxActivePeers` 30 → 50 — cycling the peer pool ~2-3× faster like WebTorrent so we find seeder windows sooner. Also confirmed the two real fixes that matter for the user's magnet flow: `MetadataFetcher` now does MSE (lands faster, see earlier entry) and the DHT txn-collision leak is fixed.

**Re-verification on a healthy swarm (BB B live)**: `torrent-cli add Fixtures/big-buck-bunny.torrent` downloaded the full 276 MB to 100% — `verify: ok=1055 bad=0 missing=0` — with **30 µTP connections** and ~0.8-1.3 MB/s. Confirms the engine (µTP transport + MSE + tuning) still passes the Phase 3 gate.

### 2026-08-07 — µTP data path proven against a real BitTorrent µTP peer

Hermetic end-to-end test: a **WebTorrent (node) µTP seeder** (5 MB file, `client.seed` + `client.listen(0)`, `utp:true secure:0`) on loopback, our CLI pointed at it via `--peer 127.0.0.1:PORT`. Result: `µTP connected` → BT handshake over µTP → unchoke → 48-block pipeline → **320/320 pieces verified**, file byte-exact. This proves the µTP transport carries real BitTorrent data (not just the utp-native echo), isolating the Odyssey "stuck at 4%" to the swarm (reachable seeders are scarce and slot-constrained — peers unchoke us, we request, then they re-choke, consistent with the user's active WebTorrent session holding upload slots).

**Bug fixed en route**: injected peers (`--peer`) are considered before `run()` starts the listener, so `utpTransport` was nil and µTP was skipped, and a lazy-transport fallback raced `startListener` (which stopped it → `write(9)`/EBADF on the in-flight SYN). Now `connectUTP` lazily creates an outbound-only transport when needed and `startListener` retires (rather than destroys) a pre-existing one, stopping it only in `Torrent.stop()`.

### 2026-08-07 — Root cause of "blocks written but nothing verifies": piece completion fix

The recurring symptom across marginal swarms (Odyssey/Incredibles/John Wilson: download trickles at 16-32 KB/s, file grows, but **zero pieces verify**, no verify-failure logged) turned out to be a real engine bug, found via block-progress instrumentation:

- **Allocated-but-never-delivered blocks are never re-requested.** `pieceBlockCursor` advances past every block of a piece on first allocation; if a peer never delivers a specific block (partial seeder / dropped request), the cursor is already past it, so `nextBlockRequest` returns nil for that piece forever. Pieces sit at e.g. 96/103 blocks indefinitely → nothing verifies.
- **Coalesced final blocks.** Some peers send a piece's final short block (e.g. the 4 KB tail) *coalesced* into the last full block. The `receivedBlocks` per-offset set then lands one short of `needed` even though all bytes are on disk.

**Fix** (`Torrent.swift`):
- **Stall detection**: `pieceLastProgress` tracks the last block arrival per active piece; `tick()` requeues any active piece idle >20 s, resetting its cursor to the next missing offset so the outstanding blocks are re-requested (possibly from another peer) while keeping already-received blocks.
- **Byte-coverage completion**: `pieceReceivedBytes` counts distinct received bytes per piece; a piece is handed to SHA-1 verification when `receivedBytes >= pieceLength` instead of when the block-offset count hits `needed`. Over-counting from overlapping/coalesced blocks is harmless (SHA-1 is the real gate).

**Verification**: John Wilson S03 (which previously stalled at 96/103 forever) now verifies pieces (19 verified and SHA-1-correct in a few minutes); BBB regression: 70 pieces verified in 60 s at 2.5 MB/s, 0 verify failures. 49 tests green. Deployed to the simulator.

### 2026-08-07 — Removing a torrent also deletes its data files

`TorrentStore.remove` only deleted the persisted `.torrent`; the downloaded data files and the `.verified` resume sidecar were left orphaned in `Documents/downloads/`. **Fix** (`TorrentStore.swift`): `remove(_:)` now also deletes every `metainfo.files` path (relative to `downloadsURL`) and the `.\(infoHash).verified` sidecar. Cleaned up the already-orphaned Odyssey/Incredibles files from the simulator container by hand.

### 2026-08-07 — Peer idle timeout + empty state

- **Peer idle timeout** (`PeerSession.swift`): a peer that sends nothing for 30 s is disconnected (closing its stream, which unblocks the read) so its pool slot frees up for a live seeder. On marginal swarms the reachable peers frequently stop delivering after a few blocks; without this they held slots forever while we kept requesting. The read loop's `readWithTimeout` wraps each length read in a task-group race with a 30 s timer.
- **Empty state** (`Views.swift`): when there are no torrents (and nothing resolving), the list is replaced by a plain `ContentUnavailableView` ("No Torrents" / arrow-down icon / "Add a magnet link or a .torrent file to start downloading.") inside a `Group` — matching `stupid-authenticator`'s empty state. Adding stays on the toolbar + button.

### 2026-08-07 — Handle `magnet://` deep links

Safari offered to open the app for magnet links (the `magnet` URL scheme was registered in Info.plist) but nothing happened — there was no `onOpenURL` handler, so the URL was dropped. **Fix** (`Views.swift`): `.onOpenURL` calls `store.addMagnet(url.absoluteString)` for `magnet`-scheme URLs, mirroring `stupid-authenticator`'s `importOTPAUTH`. Verified on the simulator with `simctl openurl "magnet:?xt=urn:btih:c9e15763..."` — the app immediately started `bootstrap: querying DHT for peers`.

### 2026-08-07 — Copy Magnet action in torrent details

`TorrentDetailView` gained an "Actions" section below Files with a **Copy Magnet** button that writes the full magnet link (`magnet:?xt=urn:btih:…&dn=…&tr=…`, built from `Metainfo` via a new `magnetLink(_:)` helper in `Views.swift`) to the pasteboard (iOS `UIPasteboard`, macOS `NSPasteboard`) with a brief "Copied ✓" label state.

### 2026-08-08 — Magnet resolution + download fixes for QxR live swarm (Backrooms 2026)

The app failed to resolve the Backrooms magnet (webTorrent: ~1.6 s; ours: never within 120 s+) and, when the `.torrent` was used directly, downloaded at 800 KB/s but **stalled at 0 pieces forever** (pieces 3+ never verified even at 262 MB). Both root-caused against `third-party/webtorrent`.

**Metadata resolution (3 bugs):**
1. **Tracker announce was gated behind the DHT sweep.** `MagnetBootstrapper.metainfoAndPeer` swept the 314-peer DHT result (concurrency 12, up to ~12 s/peer) **before** ever announcing to trackers — the round-0 tracker announce never happened in the first ~5 min. WebTorrent's `torrent-discovery` announces to trackers at t=0. **Fix**: announce to trackers immediately, sweep tracker peers first, and sweep DHT peers concurrently (task group) instead of awaiting the ~20 s DHT lookup.
2. **No `metadata_size` gate.** We requested ut_metadata piece 0 from *every* peer advertising `ut_metadata`, then waited the full 8 s fetch timeout for leechers that have no info dict. WebTorrent's `ut_metadata` reads `metadata_size` from the extended handshake and skips metadata-less peers instantly. **Fix**: `ExtendedHandshake.metadataSize` + `MetadataError.peerHasNoMetadata`; skip such peers immediately.
3. **Sequential chunk requests + long per-peer timeouts.** Now request **all** metadata pieces at once (webtorrent `_requestPieces`) and tightened timeouts (fetch 8→5 s, connect 4→3 s, sweep concurrency 12→24).

**Download (2 bugs):**
1. **Stalled pieces could never complete** (`Torrent.requeueStalledPiece`): it reset `pieceReceivedBytes` to 0 while keeping `receivedBlocks`, so already-received bytes were deduped and never re-counted → `receivedBytes` could never reach `pieceLength`, so a piece stalled at e.g. 500/512 blocks verified-loop forever. **Fix**: keep the byte counter across a stall requeue.
2. **Stalled pieces were dropped from the picker.** `requeueStalledPiece` also called `picker.clearRequested` + removed from `activePieces`; the sequential cursor had already moved past the piece, so the last ~12 blocks were never re-requested. **Fix**: keep the piece active (cursor reset to `nextMissingOffset`) so the next peer refill immediately re-requests the missing blocks; the stall timer still bounds a truly-dead piece.
3. **Requested blocks from peers that don't have the piece.** We ignored `bitfield`/`have`/have-all/have-none entirely, so requests went to leechers that could never serve them. WebTorrent filters selection by `wire.peerPieces`. **Fix**: `PeerSession` tracks a per-peer `Bitfield` (`PeerMessageID` gained `haveAll`/`haveNone`), `nextBlockRequest`/`nextPiece(available:)` only hand out blocks the peer claims to have.

**App**: `TorrentStore.addMagnet` now uses `metainfoAndPeer` and injects the metadata-serving peer straight into the download (it's a verified-reachable seeder) instead of discarding it; `add` is async to `await torrent.addPeer`.

### 2026-08-08 — Completed torrents go fully idle (no announce/DHT/listener/seeding)

Observed in the app: on every launch, **completed** torrents (restored from their `.verified` sidecar) were still announcing to trackers, running DHT lookups, binding TCP/µTP listeners, and seeding — `Torrent.run()` started `announceLoop`/`dhtLoop`/`startListener`/`tickerTask` unconditionally, and the `while` loop only broke afterward, having already fired a `.started` announce, a DHT query, and a port bind per completed torrent.

**Fix** (`Torrent.swift`): `run()` now early-returns for torrents whose resume sidecar already marks them complete (`picker.verified.allSet`) — before starting any network machinery. It just loads the bitfield, publishes the `.seeding`/complete status, and returns. Storage is deliberately left open (streaming reads reopen file handles on demand; `stop()` closes it on removal).

**Verification**: rebuilt + redeployed to the simulator. Console shows zero `announce`/`listening`/`connecting`/`nextBlockRequest` lines for the completed BBB/Sintel torrents; only the genuinely-incomplete torrents (Backrooms 9/571, John Wilson 1/1024, Cosmos 99/843) announce/listen. 49 tests green.

**Verification (live QxR swarm):** metadata resolves in ~40 s worst case (previously never within 120 s; swarm-quality dependent — webTorrent's 1.6 s run had a lucky first-peer). Download: pieces now verify through stall/requeue cycles — one run verified 13 pieces (0-8 within 90 s) at up to 1.4 MB/s; the remaining `bad`/`missing` pieces at `--stop-at` are the documented overshoot (mid-flight piece at stop). Full suite: 49 tests green. Deployed to the simulator; `simctl openurl` of the magnet resolved metadata and began downloading. Note the peer bitfield change means a peer that sends no bitfield/have is treated as a leecher and gets no requests — matches webtorrent.

### 2026-08-08 — Detail view: remove Upload field, Download shows /s, mkv streaming clarification

- **Upload field removed** (`Views.swift`): the Status section no longer shows `Upload` — we don't seed (completed torrents are idle), so it was always 0.
- **Download field units** (`Views.swift`): added `byteRateString` and the Download row now shows e.g. "1.4 MB/s" instead of the raw `byteString` (which is for file sizes, no `/s`).
- **Backrooms not streamable — expected**: the release is `.mkv`; `Torrent.contentType(forFileNamed:)` whitelists only AVPlayer-demuxable containers (mp4/m4v/mov/m4a/mp3/aac/wav), so mkv rows are `.disabled`. AVFoundation can't demux MKV even though the x265 stream inside is HEVC — this is the documented mkv/webm/avi limitation (QuickLook fallback; VLCKit future work).

### 2026-08-08 — Deletion fix: `.torrent` removal must match by info hash, not displayName

User reported a torrent (John Wilson S03) reappearing every launch after being deleted 3 times. Root cause: `TorrentStore.remove` deleted the persisted `.torrent` by reconstructing its filename from `item.name` (= `metainfo.displayName`), but the file on disk was saved under a *different* name. John Wilson was imported as a `.torrent` file (file `name` `...x264[eztv.re]`), then its persisted copy gained a `stupid-torrent-display-name` of `...x264[eztv.re][eztvx.to]` (the magnet `dn`). So `remove` tried to delete `...x264[eztv.re][eztvx.to].torrent` — which never existed — the `try?` swallowed the failure, and `restore()` re-added the torrent from the surviving file on every launch.

**Fix** (`TorrentStore.remove`): scan `torrentsURL` for any `.torrent` whose parsed `Metainfo.infoHash` equals the item's id and delete that — robust to displayName/name divergences. Data files + `.verified` sidecar were already deleted by info-hash-derived paths (unaffected). 49 tests green.

### 2026-08-08 — Torrent list & detail polish: ETA, fonts, section rename

- **List rows** (`Views.swift`): torrent titles are now `.body` (were `.headline`), and the trailing timestamp is `.body` (was `.caption`).
- **Section rename**: the download section header is now "In Progress" (was "Downloading").
- **ETA in the list**: in-progress rows show `ETA <1m`/`ETA 12m`/`ETA 3h`… (remaining bytes ÷ download rate) instead of the added timestamp; complete/no-status rows still show the added time.
- **ETA in the detail view**: the Status section gained a persistent `ETA` row — it always renders, showing `-` when it can't be computed (stalled/zero rate), rather than hiding.
- Refactored the remaining-time math into shared helpers `remainingSeconds(_:metainfo:)` and `durationString(_:)`, used by both the row and the detail view.
- Built + installed to the `NoFeedSocial iOS 26.3` simulator.

### 2026-08-08 — Peer pool mirrors webtorrent: drain-on-drop + reconnect backoff

Observed: the app hovered at ~0 / 16.4 / 32.8 KB/s (1-2 blocks/s) for minutes before jumping to 500+ KB/s. Root cause vs webtorrent: our pool only connected peers at announce cycles (60-90 s), and a connected peer stayed in `pendingPeerAddresses` for its whole session, so `pending + active` double-counted live connections — we held 3-5 peers where webtorrent held 18-55.

**Fix** (`Torrent.swift`) — mirrors webtorrent's `_queue` + `_drain()` + `RECONNECT_WAIT`:
- **Peer queue + drain**: `considerPeer` appends to a FIFO `peerQueue`; `drainPeerPool()` pops and dials while `pending + active < maxActivePeers`. Called on every new peer AND every `peerDisconnected` (webtorrent calls `_drain()` on `removePeer`), so freed slots refill immediately instead of waiting for the next announce.
- **Pending freed on connect**: `pendingPeerAddresses` is removed once the connection is established (before the blocking `session.run()`), so `pending + active` counts connecting + connected exactly.
- **Reconnect with backoff**: `scheduleReconnect` re-queues a dropped/failed peer after `[1s, 5s, 15s]` (`flushReconnect`), capped at 3 attempts; a peer that handshaked resets its budget (webtorrent resets `retries` on handshake). µTP→TCP fallback unchanged.
- `stop()` clears the queue/reconnect state.

**Verification** (live QxR swarm): pool now holds **20-47 peers** (was 2-5); ~766 connect attempts in 60 s (was ~96 in 90 s). Pieces verify through stall/requeue cycles (piece 0 reached 512/512 bytes after two 20 s stalls); speeds reach 500-880 KB/s. Full suite: 49 tests green.

### 2026-08-08 — Download pause/resume (engine + app, Phase 8 polish)

`TorrentStatus.State.paused` existed but was never published, and `TorrentItem.pauseResume()` was never wired to any UI. Implemented real pause/resume.

**Engine** (`Torrent.swift`):
- `pause()`: guard `isRunning && !isPaused`; set `isPaused`, tear the network down immediately via the new `stopNetwork()` (announce/DHT/ticker cancelled, TCP listener + µTP stopped, peer queue cleared, all peers disconnected), flush the `.verified` sidecar, announce `.stopped`, publish `.paused`. Storage stays open so streaming of downloaded pieces keeps working.
- `resume()`: guard `isRunning && isPaused`; clear the flag, reset `firstAnnounce` (so the tracker gets a fresh `.started`), publish.
- `run()` now **parks while paused** (250 ms sleep loop) instead of exiting, and on resume calls `startNetworkMachinery()` again (extracted from `run()`: announce loop + DHT loop + listener + ticker). A pause can interleave with a machinery start via actor reentrancy, so the park block also tears down machinery it finds already started (`if networkStarted { await stopNetwork() }`) before parking. Teardown announces are now gated on `networkStarted` so a never-started (paused-at-entry / completed) torrent doesn't announce `.stopped`.
- `publishStatus()` now emits `.paused` when `isPaused`.
- Peer-coordination guards: `considerPeer`/`drainPeerPool`/`scheduleReconnect`/`flushReconnect` no-op while paused, so in-flight sessions can't re-dial after a pause.
- `stop()` reuses `stopNetwork()` and clears `isPaused`.
- New `running` accessor (`isRunning`) and an `enableDHT` init flag (default `true`; off keeps `swift test` hermetic — the DHT loop otherwise fires real lookups).

**App**: `TorrentItem.isPaused` (from the broadcast state) + `togglePause()` (calls `torrent.pause()`/`resume()`; the status/run tasks stay alive across both). UI: leading swipe action "Pause"/"Resume" on list rows, a `pause.circle` icon + "Paused" caption on paused rows (instead of pie/ETA), and a Pause/Resume button at the top of the detail Status section.

**Tests** (`TorrentPauseResumeTests`, +2 → 51 total): `pauseAndResumeControlDownloadState` — pause/resume before run are no-ops; waits for `torrent.running`, then pause → `.paused` with 0 peers, resume → `.downloading`, pause again → `.paused` (tracker-less BBB metainfo + `enableDHT: false`, so no network beyond loopback). `pauseIsNoOpForCompleteTorrent` — a sidecar-complete torrent stays `.seeding` through pause/resume.

**Verification**: `swift test` 51 green; live `torrent-cli add Fixtures/big-buck-bunny.torrent --stop-at 2MB` confirms the refactored `run()` (machinery start, park loop, `networkStarted`-gated teardown) still downloads and verifies from the live swarm.

Note: paused state is intentionally not persisted — a relaunch resumes an in-progress torrent (the app already restores progress from the `.verified` sidecar).

### 2026-08-08 — Magnet metadata resolution: 200s → ~4s (Backrooms live swarm)

Benchmarked the Backrooms magnet (`3b124452…`) with a new `torrent-cli resolve` command (times `MagnetBootstrapper.metainfoAndPeer` only; `add` skips bootstrapping once a `.torrent` is saved). Baseline: **200.3 s**. Final: **2.9-8.4 s** (warm DHT cache), **4.1 s** cold cache. WebTorrent: ~1.6 s (lucky first-peer). Root causes vs webtorrent and fixes:

1. **Batch-then-sweep discovery → streaming pool** (`MetadataExchange.swift`). The old flow announced to ALL trackers (awaiting the slowest — a dead UDP tracker gated the sweep for its full 15 s), then drained DHT peers only after the full lookup, then swept fixed 300-peer batches. Rewrote `metainfoAndPeer` around a `PeerAccumulator` actor: trackers and DHT append peers as each response lands, and a continuous `sweepStreaming` loop drains the pool with N workers, refilling each slot the moment it frees — no announce gate, no batch boundaries, no inter-round sleeps.
2. **`connect(9)` EBADF storm — the big one.** `PeerStream.connect`/`send` ran the blocking syscall on `Task.detached` (cooperative pool). ~8 threads means 40+ concurrent connects queue; a peer's 3 s timeout task then closes the stream while a queued `connect()` is still pending, so `connect()` runs on a closed fd → EBADF. Reproduced in isolation: 40 concurrent connects = 24× EBADF + 16× timeout. Fixed by (a) running connect/send on a dedicated `Thread` (true parallelism — 40 connects now drain in 2 s, was 15 s) and (b) arming the per-fetch timeout only AFTER connect completes (connect has its own 2 s budget). This alone took the sweep from 0 peers reaching MSE to several completing handshakes.
3. **DHT lookup short-circuited at the first peer** (`DHTClient.lookup` had `if !peers.isEmpty { break }`) → sparse swarms returned 1 peer. Removed it: the full iterative closest-node search now returns 554 peers for Backrooms (was 1).
4. **DHT peer cache** (`DHTClient`): persisted live peers per infohash (`stupid-torrent-dht.peers`, mirroring bittorrent-dht's peer store). `cachedPeers(infoHash:)` emits up to 500 cached peers at t=0 before any network query — warm resolutions start from known-reachable peers. Also added cancellation checks so `dhtTask.cancel()` takes effect promptly.
5. **Per-fetch timeouts tightened** to match webtorrent's cycle speed: connect 3 s→2 s, metadata fetch 5 s→3 s, sweep concurrency 24→48, retry-once only for `PeerStreamError.closed` (a timed-out peer stays dead). UDP tracker receive timeout 15 s→5 s (a packet-dropping tracker no longer stalls every round).

`PeerStream.connect`/`send` thread change applies to the download path too (same pattern). New `torrent-cli resolve <magnet>` benchmark command kept (it's the dev harness for future regressions). 51 tests green; `add` flow verified end-to-end (metadata resolved, `.torrent` saved, known-good metadata peer injected into the download).

### 2026-08-08 — Known-good peer cache (warm-path follow-up)

Timeline tracing of a 7.6s resolve showed the first ~5s was spent draining the 500 cached `get_peers` records — which are ~99% stale/NAT'd garbage, same as tracker lists — before the fresh tracker peers hit a live seeder. Raw DHT records are not "known-reachable", so caching them wholesale just delays the lottery.

**Change** (`DHTClient.swift`): the peer cache now stores a `good` flag per peer (line format `… <port> 0|1`). `cacheKnownGood(_:for:)` marks peers that completed a real handshake / served metadata as `good`, persists them immediately, and orders them FIRST so the next resolution for that infohash retries them before the stale records. `MagnetBootstrapper` calls it with the metadata-serving peer on success. Cached good peers for Backrooms: `151.243.141.9`, `69.4.196.10`.

### 2026-08-08 — Detail view: Pause/Resume + Copy Magnet moved to toolbar kebab menu

`TorrentDetailView` (Views.swift): the Pause/Resume button (previously the first row of the Status section) and the whole "Actions" section (Copy Magnet) are replaced by a single kebab menu (`ellipsis.circle`) in the navigation bar's top-right. Pause/Resume still only appears for incomplete torrents; Copy Magnet shows its temporary "Copied" checkmark state in the menu label. Removed the now-empty Actions section. `swift build` green.

### 2026-08-08 — Fix: kebab menu "pulsing brightness" every second

The 1s ticker called `publishStatus()` unconditionally, and `StatusBroadcast.publish` always yielded — even when nothing changed. Each identical snapshot replaced `TorrentItem.status`, invalidating every SwiftUI observer, so `TorrentDetailView` rebuilt its toolbar `Menu` every tick (the visible brightness pulse).

**Fix**: `TorrentStatus` is now `Equatable`; `Torrent.publishStatus()` caches `lastPublishedStatus` and skips the publish when the snapshot is unchanged. Idle/seeding/complete torrents now emit one status and stop; active downloads still publish each second (rates/verified change, which the Status section legitimately needs).

**Verification**: 53 tests green (incl. `pauseAndResumeControlDownloadState`, which exercises repeated `publishStatus` calls). Deployed to the simulator.

### 2026-08-08 — Fix (round 2): kebab menu pulse for active downloads

The dedupe fix above stopped publishing identical snapshots, but an **actively downloading** torrent still changes every tick (rates/verified), so `TorrentDetailView.body` kept re-evaluating each second and SwiftUI rebuilt the toolbar `Menu` — the pulse persisted on the iPhone.

**Fix**: the toolbar menu no longer reads the churning status. `TorrentItem` gained change-guarded stored flags `isPaused`/`canPause` (updated in the status subscriber only when they actually flip), and the toolbar `Menu` moved into a child view `TorrentDetailMenu` that observes only those stable flags (plus its own `copiedMagnet`/`confirmDelete` state). The parent detail body still re-renders for the Status section, but the menu view's inputs are stable, so its toolbar item is not rebuilt.

**Verification**: `swift build` + 53 tests green; deployed to the iPhone.

### 2026-08-08 — Copy Magnet: remove temporary "Copied" label state

`TorrentDetailMenu`'s Copy Magnet item now always shows "Copy Magnet" + `link` icon; the 1.5s "Copied"/`checkmark` state (and its `copiedMagnet` `@State`) was removed — the menu still copies to the pasteboard on tap. Deployed to the iPhone.

### 2026-08-08 — Paused state persists across restarts

Previously paused was intentionally not persisted (a relaunch resumed the download). Now `TorrentStore` persists paused info-hashes in `Documents/paused.json` (mirrors `added-dates.json`):

- `TorrentStore.togglePause(_:)` — the single entry point for pause/resume (detail menu + list swipe now call it); flips the item and adds/removes its id from `pausedIDs`, saving immediately. `remove(_:)` also clears the id.
- `Torrent.init` gained `startPaused: Bool = false`; `TorrentStore.add` passes `pausedIDs.contains(key)` so a restored-paused torrent starts with the flag set.
- `Torrent.run()` publishes status right after the machinery-start decision, so a paused-at-entry torrent immediately emits `.paused` (previously it parked silently and the UI showed stale `.downloading` until resume).

**Test**: `startPausedTorrentParksAndPublishesPaused` — a `startPaused` torrent publishes `.paused` with 0 peers, and `resume()` moves it to `.downloading`. 62 tests green. Deployed to the iPhone.

### 2026-08-08 — Detail view: hide Download/ETA/Peers while paused

When a torrent is paused, its status shows zero rates and no active peers, so `TorrentDetailView`'s Status section now hides the Download, ETA, and Peers rows (`!item.isPaused` guard); Progress and Pieces stay visible. Deployed to the iPhone.

### 2026-08-08 — Detail view kebab menu: plain ellipsis icon + Delete

- Kebab icon changed from `ellipsis.circle` to the ring-free `ellipsis`.
- Added **Delete** to the kebab menu (destructive role, divider above it) with a `confirmationDialog` before removing. `TorrentDetailView` now receives the `TorrentStore` (passed from `ContentView.navigationDestination`) and dismisses after `store.remove(item)` — same delete path as the list's swipe action (removes `.torrent`, data files, and `.verified` sidecar).

### 2026-08-08 — µTP for the metadata fetch + DHT lookup streaming

**µTP metadata fetch** (`MetadataExchange.swift`): `MetadataFetcher` now has `fetchUTP(from:transport:)` — µTP (BEP 29) with a plaintext BT handshake (µTP is its own transport; MSE stays TCP-only, mirroring the download path). The protocol exchange (BT handshake → extended handshake → ut_metadata `_requestPieces`-style all-pieces burst) was extracted into `performMetadataExchange(stream:)` shared by both transports. `MagnetBootstrapper` creates one outbound-only `UTPTransport`, and `fetchMetadata` **races µTP + TCP per peer** (webtorrent's `utpOutgoing` + `tcpOutgoing`): first success wins, loser cancelled; both share the same connect/metadata budget so dead peers still cost ~one timeout. Verified: 5 µTP connects + 4 TCP MSE handshakes in a single resolve run.

**DHT lookup streaming** (`DHTClient.swift`): `lookup` gained an `onPeers` callback (per-`get_peers`-batch delivery, webtorrent's streaming model) and an early-exit at 200 peers so the sweep is fed long before the 20s budget elapses. `MagnetBootstrapper` feeds each batch into the pool immediately.

**Result**: resolve went from never-in-120s → 200s → ~2.9-10s. µTP reaches more peers but does NOT change the resolve time on this swarm — the bottleneck is not transport. Timeline traces show ~5-6s is spent draining the 500 cached `get_peers` records (all stale/NAT'd) and waiting on slow tracker announces (~5.9s for the bulk), before a live tracker peer serves metadata at ~7s. **WebTorrent's ~1.6s comes from a live DHT node**: it ingests `announce_peer` records continuously, so its peer store holds currently-active peers and the first connection attempts hit them. We don't ingest inbound DHT queries (a pure `get_peers` client), so our store is only ever `get_peers` garbage. Closing that gap = implementing inbound DHT query handling (`ping`/`find_node`/`get_peers`/`announce_peer`) + announcing ourselves (BEP 5 node, not just client). 51 tests green.

### 2026-08-08 — DHT is now a node, not a client (BEP 5 inbound queries + self-announce)

The remaining gap to webtorrent's ~1.6s resolve is its **live DHT peer store**: a running DHT node ingests `announce_peer` records continuously, so at resolve time it already has currently-active peers for the swarm and the first connection attempts hit them. We were a pure `get_peers` client — our store only ever held stale `get_peers` records, so every resolution re-drained the dead-peer lottery.

**Changes** (`DHTClient.swift`, `Torrent.swift`):
- **Inbound query handling** in `handleResponse` (was: queries dropped): answers `ping`, `find_node`, `get_peers` (with our cached peers + closest nodes + a token), and `announce_peer` (verifies a per-process-secret token, then stores the announcer as a **live peer** in the cache — the store webtorrent builds). Bad tokens get a 203 error. The receive loop switched to `receiveFrom` so announce_peer has the sender's address.
- **`cacheLivePeers`**: announced peers are inserted ahead of older `get_peers` records (a peer that just announced is, by definition, currently active) — `cachedPeers` now returns confirmed-good, then live-announced, then the rest.
- **Self-announce** (`announce(infoHash:port:)`): gets a token from the closest nodes (reusing table tokens where present), then `announce_peer`s our listen port — so the swarm's DHT stores us. Wired into `Torrent.dhtLoop` (every cycle) and the bootstrapper.
- `DHTClient` gained `addNode(_:)` (PORT-message/webtorrent `dht.addNode`), a `localPort` accessor, `startListening(port:)`, and a configurable `peerCacheURL` for test isolation.
- New `torrent-cli dht-node <infohash>` diagnostic.

**Verification**:
- New loopback tests (`nodeAnswersQueriesAndStoresAnnouncedPeers`, `nodeSelfAnnounce`): node answers ping/find_node/get_peers, rejects a bad announce token, stores an announced peer and serves it back in a later `get_peers`, and `announce()` round-trips a token + stores us at the peer node. 53 tests green.
- **Live**: `dht-node` on the Backrooms infohash does a 438-peer lookup and `DHT: announce 3b124452 to 3 nodes` — the node announced itself to real swarm DHT nodes with valid tokens. Resolve unaffected (3.3-7.0s); the live-store benefit accrues to the long-running app node (its `dhtLoop` announces every 120s), not a one-shot CLI resolve.

### 2026-08-08 — Persistent app-lifetime DHT node (`DHTNode`)

The node's value comes from being a *stable* participant, but `Torrent.dhtLoop` created a fresh `DHTClient` every 120s — a new random node ID + new ephemeral UDP socket each cycle, so nodes that learned us queried a dead identity and we never built a durable DHT position.

**Change**:
- New `DHTNode.swift`: an app-lifetime shared node — ONE `DHTClient` with a **persisted node ID** (`stupid-torrent-dht.nodeid`, stable across launches) and a live socket for the whole session. `DHTNode.shared()` creates/returns it (lock-protected, starts the receive loop); `DHTNode.stop()` for tests/shutdown.
- `Torrent.dhtLoop` uses `DHTNode.shared()` instead of constructing a client per cycle — all torrents participate as one stable node, and the live peer store + routing table accumulate across the session and across launches.
- `MagnetBootstrapper` uses `DHTNode.shared()` (and no longer stops it — it's shared), so magnet resolutions leverage AND contribute to the same warm store as downloads.
- `dht-node` CLI diagnostic switched to the shared node (prints the node ID).

**Verification**: 53 tests green (hermetic tests untouched — they gate on `enableDHT: false` and never touch the singleton). Live: two separate `dht-node` processes report the **same persisted node ID** (`112b4c99`), and the announce now reaches **11 real DHT nodes** (was 3). Resolve unaffected (2.4-8.5s, swarm variance); `add` flow verified end-to-end.

### 2026-08-08 — Keep the screen awake while downloading (`IdleTimer`)

The engine (DHT node, downloads) only runs while the app is foregrounded, and an iOS auto-lock backgrounds + suspends the app — killing the node mid-download. Prevented via `UIApplication.isIdleTimerDisabled`.

**Change** (`IdleTimer.swift`, `Views.swift`): `ContentView` sets the idle timer based on `shouldKeepAwake` = any magnet resolving (`resolvingItems` non-empty) OR any torrent in the `.downloading` state (paused/complete/error don't keep the screen awake). Applied via `.onChange(of: shouldKeepAwake)` and re-applied on scene-phase changes, so a resume from background restores the right state. Follows Apple's guidance of disabling only while needed (battery).

**Verification** (simulator console): on launch `idle timer enabled`; opening a magnet flips to `idle timer disabled (auto-lock off)`; when the resolve ends (success or timeout) it flips back to `enabled`. iOS build via xtool compiles clean; 53 tests green. Note: the app's first resolve in a fresh install on the marginal Backrooms swarm still hits the cold-cache dead-peer lottery (CLI's ~2s times are its warm DHT peer cache) — expected until the app's node warms up; not a regression.

### 2026-08-08 — Reliable magnet resolution (no resolve timeouts)

A fresh-install app resolve timed out at 90s on the marginal Backrooms swarm while the CLI (warm cache) resolved in ~2s and even a **cold** CLI resolved in ~15s — the app's sim DHT returned 0 peers and the single tracker announce's peers were all dead. "Timing out is unacceptable" → fixed three ways:

1. **Tracker re-announce loop** (`MetadataExchange.swift`): the streaming-sweep restructure had dropped the old round-based re-announce — trackers announced ONCE, so an all-dead first list meant 90s of sweeping stale peers. Restored as a background `trackerTask` that re-announces every 15s, feeding fresh peer lists into the pool (new lottery tickets as the swarm churns). Cancelled on success/timeout.
2. **Resolve deadline 90s → 180s**: the app no longer gives up on a swarm that has seeders but is slow to surface them (worst-case CLI baseline was 200s).
3. **DHT node warm-up at app launch** (`DHTNode.warmUp()` called in `stupid_torrent_clientApp.init`): bootstraps the shared node's routing table in the background, so the first magnet resolve doesn't pay a cold 8s bootstrap inline and queries a warm table (also starts accumulating the live peer store immediately).

**Verification**: cold-cache CLI resolve x3 all succeed (21.4s first, then 3.3s/3.0s as caches warm); 53 tests green. Simulator: at launch the node is already live (`DHT: announce … to 8 nodes`, warm-up ran), and adding the Cosmos Laundromat magnet resolves and persists within ~20s (sweep-cancelled `CancellationError`s confirm a peer won; `.torrent` saved; idle timer held disabled while downloading).

## 2026-08-19 — Migrate to stupid-app CLI and release build 4 to TestFlight

Migrated the project from the old xtool/scripts flow to the `stupid-app` CLI:
added `stupid-app.yml` (app product + icon, no extensions), removed `xtool.yml`,
and added an empty `App.entitlements`. Update the dev/release command surface in
AGENTS.md, README, `.env.example`, and `docs/planning.md` to `stupid-app build`,
`stupid-app run --simulator` / `run --network`, and `stupid-app release archive` /
`release upload --wait`. The `torrent-cli` executable product is still ignored.

Bumped `CFBundleVersion` 3 → 4 (marketing 1.0.0) and released with the CLI:
`signing setup --kind distribution`, `release archive`, `release upload --wait`.
Build `d8895c7f-57a9-46c6-aec4-7c7ee8592b9c` is `VALID`, internal
`READY_FOR_BETA_TESTING`, external `READY_FOR_BETA_SUBMISSION`.

## 2026-11-24 — Torrentio search (Search tab)

Added torrent discovery. Torrentio has no free-text endpoint (it is ID-keyed), so search runs
through Stremio's Cinemeta (`v3-cinemeta.strem.io`) for IMDb metadata, then Torrentio
(`torrentio.strem.fun`) for streams.

- `Sources/StupidClientCore/TorrentSearch.swift` — `CinemetaClient` (search + series detail),
  `TorrentioClient` (streams), models, and pure parsers. Torrentio's `title` is parsed for seeders
  (`👤`), size (`💾`) and provider (`⚙` — parsed by Unicode scalar because the gear carries VS16 and
  Swift's grapheme-based regex rejects a bare U+2699). Stream magnets use
  `behaviorHints.filename` (or a file-name-looking title line) as `dn`, keep the scrape's
  `tracker:` sources, and fall back to four public trackers when the scrape has none. Invalid info
  hashes are dropped.
- `Sources/stupid_torrent_client/SearchView.swift` — Search tab with a debounced `.searchable`
  list (posters, title, year, kind), a series season picker (specials/season 0 filtered) and
  episode list, then Torrentio streams showing quality · size · provider · seeders. Tapping a
  stream adds the magnet and flips the row to an "Added" checkmark; long-press copies the magnet.
  Errors render inline with a retry.
- `ContentView` is now a two-tab `TabView` (Torrents / Search) and the library moved to
  `TorrentLibraryView`. The player cover, scene-phase/idle-timer handling, magnet URL handling and
  the shared add-error alert stay on `ContentView` so they work from either tab.

Tests: 8 hermetic `TorrentSearchTests` cover stream/search/series parsing, magnet encoding and
tracker fallback, and dropping malformed info hashes. Verified live in the simulator: search
"severance" → season 1 → E01 streams, adding the Rutracker 4K stream resolved in ~25 s and showed
up in the library; "the matrix" lists movie streams with seeders/size/provider.

Known limitation: a season-pack stream adds the whole torrent (the engine has no per-file
selection yet); the row names the file Torrentio would play.

## 2026-11-24 — Search and library design audit fixes

Audited the Search tab and library against the Stupid iOS design rules and fixed what it found.
Most of these edits were already swept into `f91f47a`; this entry documents them.

- Streams list: file names render on one line with middle truncation (iOS was hyphenating dotted
  release names), row separators run full width, and each row is one accessibility element (VoiceOver
  had read the seeder count three times). Each row has a trailing download icon. While the magnet
  resolves the row shows a spinner; once added it links to `TorrentDetailView`, pushed in the Search
  stack. Adding plays a success haptic. Rows are grouped by resolution (4K / 1080p / 720p / 480p /
  Other) when there is more than one. The title is the episode name, with show and SxEy as the
  navigation subtitle. Streams load once, so popping back from the detail view does not refetch.
- `TorrentioStream.size` (raw string) became `sizeBytes` (Torrentio uses 1024-based units, so
  "263.34 MB" is 276,134,947 B) and is formatted with `byteString`, the same as the library.
  `releaseName`, `resolution`, `isEpisodePack` and `isMultiSeasonPack` were added. A pack is a
  release whose name has no SxxEyy marker while its listed file has one. Rows label these
  "Season pack" / "Multi-season pack" because adding one downloads the whole torrent.
- Search results: `CinemetaClient.search` returns `MediaSearchResults`, shown as "TV Shows" and
  "Movies" sections instead of interleaved. The section whose top result best matches the query
  comes first. Rows show name and year. A toolbar spinner shows while a query is refined. The empty
  state is "Find Movies & TV".
- Series: a poster/year/overview header, and the season picker moved to a toolbar menu.
- Tabs use `Tab(role: .search)` on iOS 18+/macOS 15+. The iOS 27 simulator still renders it as an
  ordinary tab with a top search field.
- Library: swipe-to-delete and the detail menu both confirm with a centered `.alert`
  (`deleteTorrentAlert`, "Delete Torrent", stating the downloaded files are deleted). This replaces
  the unconfirmed swipe and the action-sheet `confirmationDialog`. "Completed" uses the native
  `Section(isExpanded:)` with `.listStyle(.sidebar)`. The Add sheet is titled "Add Torrent" and has a
  Cancel button. `PieProgressView` fills with the tint instead of hard-coded blue.

## 2026-11-24 — Paste button and pack names

- The Add sheet no longer reads the clipboard when it appears. That read triggered the system
  "would like to paste" prompt every time the sheet opened. A native `PasteButton` next to the
  magnet field fills it instead, and it never prompts. The `clipboardString()` helper is removed.
- `TorrentioStream.magnetName` is the magnet `dn`. Multi-episode packs use the release name (with a
  trailing "…" stripped). Other streams keep the file name. Because `dn` becomes
  `Metainfo.displayName`, a pack used to appear in the library under a single episode's file name.

## 2026-11-24 — Search on Apple TV and tvOS design fixes

- New `StupidClientUI` target and library product, which the iOS app and `TV/` both depend on. It
  holds the search screens (moved from the app target) and `deleteTorrentAlert`. The search view is
  now `TorrentSearchView(store:detail:)`; the host passes the torrent detail screen that an
  already-added stream opens.
- On tvOS, results are horizontal poster rows (`MediaLockup`: borderless `NavigationLink`, poster
  with `.hoverEffect(.highlight)`), one row each for "TV Shows" and "Movies". The season picker is
  inline (it renders as a segmented control) instead of a toolbar menu. The streams list shows the
  show/episode line as a row, since tvOS has no navigation subtitle. Copy Magnet, haptics, row
  separators and `controlSize` are iOS-only.
- The TV app is a `TabView` with Torrents and Search (`role: .search`) tabs. Library changes:
  - An empty state with an "Add Magnet Link" action.
  - "In Progress" and "Completed" sections.
  - Row status reads "12% · ETA 4m", "Paused · 12%", "Connecting" or the total size, instead of
    four double-spaced values.
  - Add Magnet Link is pushed in the library stack instead of being a full-screen cover, which
    rendered transparent over the tab bar. It is a standard list (field, Add Torrent, an iPhone
    keyboard footer and "Free Films"), with no echoed link and one size per group.
- TV detail: Files come first, then Status (whole-number progress, no piece count), then a separate
  actions section. Delete uses the shared centered alert instead of an action sheet.
- DEBUG launch arguments for screenshots without a remote: `-SearchQuery <text>` (the TV app opens
  the Search tab), `-SearchOpenFirst` and `-SearchOpenEpisode`. On Xcode 27, `stupidsim` cannot
  send remote input to tvOS simulators, and there is no Simulator.app to drive.

Verified on a temporary Apple TV simulator: empty library, search results, series with season
picker, streams, Add Magnet Link, library and detail. The delete alert and focus states were not
exercised, because there is no remote input. The iOS search flow was re-checked after the move.
