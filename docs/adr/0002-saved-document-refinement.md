# 0002 Retain the original document binding during local voice refinement

## Decision

A local draft derived from saved facts can enter the existing revision session.
Keep the original action, editor capture, provider, record identities, record
contents and local-use revision pinned. Validate them before recording, after
provider authorization, on completion, before restoring a version and before
Copy or Insert. Send the current draft and revision instruction to the same
local provider. Do not reattach the saved records to the revision prompt.

An alternative was a separate session actor owning a fresh document lookup for
every edit. It would isolate asynchronous work, but a new lookup could bind to
a different foreground document or a Cadence control. It also creates another
owner for microphone cancellation, draft history and insertion. The existing
coordinator already owns those effects and can check the original identity
without recapturing focus. A later extraction should move the whole lifecycle
together and retain these invariants.

## Failure and recovery

An invalid memory snapshot clears all dependent versions. A synchronous
revocation stops capture immediately and drains only the captured audio task
before releasing the original voice lease. A failed style change retains the
previous draft only while its authorization is still current. Fact-backed
versions remain excluded from ordinary history. Session-only and mixed facts
still require a new request.

This choice adds encrypted reads and document revalidation on interactive paths.
The request compiler benchmark excludes those costs. Measure the full interaction
on a signed Mac before enabling the preview by default. No store migration,
new permission, network route or rollout default is involved. To roll back the
preview, disable local use of saved facts without deleting the encrypted store.
