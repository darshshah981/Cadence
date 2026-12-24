# Cadence session ownership decision

## Decision for this candidate

Keep the existing coordinators and move irreversible operations behind narrow ownership checks. The current source has separate recording, generation, review and insertion lifetimes. Replacing them with a single cancellable task would simplify cancellation propagation, but cancellation alone cannot recall queued editor events or distinguish a completed recording from a pending history write. A rewrite during the verification pause would also remove the comparison baseline.

| Operation | Owner and retirement rule | Residual risk to investigate |
| --- | --- | --- |
| Audio | Voice lease plus stream identity. Stop capture, drain or cancel ingestion, finish the engine and release that lease. A missing-ending recorder has its own indicator ID. | Delayed driver callbacks, device changes and competing meeting sessions. |
| Speech models | One app-owned install task tracks the explicitly chosen model across screens. Cancellation requests retirement before another download can start. Capture and startup use local folders. | The dependency can finish writing files after cancellation. Inspect cache replacement and tokenizer fallback before claiming network isolation. |
| Provider changes | Connection, activation, removal and startup reconciliation share a process-local lock. The library save commits the connection. Retain keys that may still belong to a saved configuration. | A second process is outside the lock. If the library is unreadable, defer destructive cleanup. Reconcile against the readable library before removing orphaned keys. |
| Paused review | The presentation revision, action generation, document, memory access and draft lifetime govern recovery. | A late target failure must not cover a newer session with a retry notice. |
| Writing | Action, generation and attempt identify the accepted result. The generation race resolves one continuation, releases child handles and rejects dispatch when already resolved. | A provider may accept a request before cancellation reaches it. Inspect actual route and late-result behavior. |
| Memory | The document scope controls retrieval. A frozen fact snapshot carries the earliest deadline across generation, review and recovery. Continuous time bounds an active lifetime across sleep and clock rollback. | No persistent monotonic clock across reboot. Reopening the store still depends on stored dates and fresh authorization. |
| Editor | The capture token owns a single posting reservation. Verify foreground after any handoff and again at the end. Stop on uncertainty and preserve eligible recovery text. | A process-only target cannot prove a field. A change can race the final check. No exact readback permission is added. |
| Clipboard | Dictation compares the pasteboard change count before replacement. User Copy is a separate explicit action. | Another process can change the clipboard during the system call. Keep manual recovery available. |
| History | Retention permit and source identity belong to the originating recording. A new recording or changed retention must never revive an old permit. | Review concurrent deletion, disablement, interrupted saves and stale callbacks on disposable data. |
| Compose review | Each published state gets a revision. Queued actions must match it, including after Undo to identical text. A retiring session holds its own microphone lease through engine cleanup. | Check rapid cancellation, permission expiry during refinement and delayed Insert after a manual edit. |
| Meeting capture | The saved note records a recording ID before capture. Stop owns startup cancellation and queue drain. The first overflow requests Stop and schedules a gap marker after all admitted writes. | System startup and outstanding disk writes can still take time to return. Limits of 480,000 queued samples, 1,024 writing operations and 256 live chunks are provisional. These limits exclude upstream buffers and decoder memory. |
| Meeting edits | Failed saves track note IDs in memory. Retry reads current text. File identity, size and modification time guard later changes. | A concurrent filesystem replacement can race a check. Quitting can lose unsaved edits. An unread note can pause orphan recovery across launches. |

## Calendar ownership

The service checks a connection generation before credential writes and after network waits. AppModel independently owns the sign-in and refresh tasks, pending notification and event list. Sign-out and configuration changes retire pending work. A refresh cannot replace credentials that changed while it was awaiting a response. The current design serializes refresh requests per AppModel. Cross-process Keychain mutation and notification delivery during sign-out remain unverified.

## Migration and rollback

Calendar tokens and cache records gain optional random scope IDs. New Calendar-linked notes store a scoped event key. Old unscoped notes remain readable and are never automatically matched to a new connection. Earlier clients can ignore the scope fields and may display a stale cache. Sign out before rolling back Calendar, check for a removal warning, and retain all meeting documents and audio.

Meeting recording metadata adds the optional `hasAudioWriteGap` field. Older files have no such marker. The field identifies an observed interruption and cannot detect every historical gap. Preserve the original note and audio before downgrading. Avoid reprocessing an interrupted recording in an older client that ignores the marker. Unknown note schema versions are deferred. The only new preferences archive is version 1 of `Cadence.composeProjectStyles`. It stores up to 16 local labels, UUIDs and closed tone and length choices. Unknown versions or unreadable data are left in place. Earlier code ignores this key. Remove individual styles from Settings before rollback if their labels should not remain on disk. Never clear the app preferences domain, Keychain, history, meeting audio or saved facts as a rollback step.

A future session implementation should first own only the provider attempt, then one audio lease, then the insertion reservation. Keep each existing interface as the rollback point. Only one implementation may perform side effects. Compare authorization decisions using synthetic inputs without sending or posting twice. If ownership is unclear, refuse the write and leave the permitted recovery action available.

## Measurement decision still open

No architecture benchmark has run. Once authorized, compare the same machine, OS, speech model, provider and audio route against `1a60cbe4`. Use the paired trials and acceptance criteria in [section 10](research/wispr-flow/CADENCE_COMPLETION_CHECKLIST.md#10--quantitative-acceptance). Report cold starts separately. Count cancellations, duplicate or misdirected writes, lost audio, stale completions, retained bytes, median and p95. Measure key-down, actual screen presentation and exact editor readback independently. Reject any design that gains time by skipping authority checks, dropping failures or claiming a cursor movement proves content.
