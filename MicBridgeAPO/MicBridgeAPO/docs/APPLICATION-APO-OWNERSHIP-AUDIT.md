# Application / APO Ownership Audit

**Scope:** read-only source audit of `integration/rc2749-ui2757-install-repair`.
**Purpose:** establish the current ownership boundary before changing installer publication or receipt semantics.
**Safety:** this document records source behavior only. It does not authorize deleting receipts, rewriting historical evidence, changing endpoint Registry state, or publishing an application/APO partial update.

## 1. Current publication model

The application setup path in `install.ps1` builds its publication list from every `$verifiedPackage.VerifiedFiles` entry and adds `install-manifest.json` plus `install-manifest.p7s`. The required payload explicitly includes `MicBridgeAPO.dll`, installer/UI files, and support modules.

The signed release manifest therefore authenticates a shared package containing both application files and the APO DLL. The application file transaction is atomic per file, not a single filesystem-wide atomic swap; it stages and hashes files, retains backups, publishes each file, and records durable journal checkpoints.

## 2. Existing application transaction

`tools/MicBridge.ApplicationFileTransaction.psm1` provides:
- staged source-hash verification and destination snapshots;
- a protected transaction directory and durable backup files;
- per-file atomic replacement and post-publish hash checks;
- a transaction journal with `Staged`, `BackedUp`, `Published`, and `RolledBack` states;
- explicit resume and restore entry points, with foreign-edit/path/reparse-point checks;
- append-only local-time event records.

The installer calls `New-MBApplicationFileTransaction` for application publication and calls `Restore-MBApplicationFileTransaction` if publication fails before the application receipt is created. This transaction does not coordinate APO Registry/COM changes or the existing APO transaction receipt.

## 3. Existing application receipt

`tools/MicBridge.ApplicationInstallReceipt.psm1` creates a machine-bound DPAPI receipt at the fixed path `Program Files\MicBridgeAPO\application-install.receipt`. It binds the signed release manifest identity and the hashes of the listed installed files. It deliberately reports:
- `OwnershipProven = false`
- `ComOwnershipProven = false`
- `IsExecutionAuthorized = false`

**Upgrade blocker found:** receipt creation refuses to overwrite an existing `application-install.receipt`. The application installer currently attempts to create that same fixed-path receipt after publishing files. If an earlier application receipt already exists, receipt creation fails; because the new receipt was not created, the catch path rolls the file transaction back. This is fail-safe against an unreceipted update, but it means a second application-only installation cannot complete until receipt versioning/rotation is designed.

## 4. Existing APO receipt boundary

Before application publication, `install.ps1` enumerates `ProgramData\MicBridgeAPO\install-transaction-*.receipt`. If any exist, it logs `ApplicationSetup.APOReceiptConflict` and stops before publishing files. This is currently the correct fail-closed behavior because the application payload includes `MicBridgeAPO.dll` and shared support files authenticated by the APO release receipt.

The device's last reported inventory contained ten historical machine-bound APO receipts (eight Schema 2 and two Schema 3), with empty endpoint IDs in those receipt records. That inventory is historical, not a current live read. Those receipts must remain preserved and must not be treated as disposable duplicates.

The guard is deliberately conservative: it blocks on the presence of any matching receipt rather than guessing which historical records are active, rolled back, or superseded. A future design may classify them only through the existing receipt validator and validated rollback transaction identities; it must not infer status from filename, timestamp, or schema alone.

## 5. Build and test coverage

The build workflow stages the application transaction and receipt modules and runs their tests under PowerShell 7 and Windows PowerShell 5.1. The tests cover file publication/rollback/resume, durable backups, tamper and traversal rejection, receipt manifest/signature binding, machine binding, and the cross-receipt fail-closed guard.

These are CI fixture tests. They do not prove successful production installation on this device, nor do they exercise live HKLM endpoint registration, AudioDG loading, or the current state of the ten device receipts.

## 6. Required design before enabling upgrades

1. **Separate signed provenance domains.** Define an application payload/manifest/receipt that does not claim ownership of the APO DLL or endpoint registration. Define the APO payload/manifest/receipt for the DLL and APO state. Do not merely filter the DLL out of the old receipt while retaining a manifest that still authenticates it.
2. **Preserve legacy evidence.** Keep old APO receipts immutable. Build a read-only compatibility classifier that validates their signatures, manifest identity, installed hashes, transaction identity, and completed-rollback status. Ambiguous records continue to block.
3. **Version application receipts.** Replace the single fixed receipt with a transaction-specific or safely rotated receipt history. A new receipt must be fully verified before the previous active receipt is retired from active selection; history is retained.
4. **Coordinate shared releases.** When a release changes both application files and the APO DLL, use one coordinator with preflight, durable snapshots, staged publication, cross-domain verification, receipt commit, and rollback. A partial commit must not be reported as success.
5. **Add fault tests.** Cover first install, second application-only update, APO-only update, coordinated update, pre-existing application receipt, ten legacy APO receipts, rolled-back historical receipts, interruption between domain publishes, interruption during receipt commit, foreign edits, and fresh-process recovery.
6. **Keep endpoint safety unchanged.** No weakening of signature/provenance gates, ownership checks, operation locks, rollback validation, or endpoint identity checks. No automatic deletion or rewriting of historical receipts.

## 7. Decision

**Do not remove the current APO-receipt guard and do not enable application-only updates yet.** The present source has useful per-file transaction and application receipt primitives, but it lacks the separate signed provenance domains, receipt history semantics, and cross-domain coordinator required to safely upgrade an installation with existing APO receipts.

The next implementation increment should be the provenance-domain design and compatibility tests, not a bypass of the guard.