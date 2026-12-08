# Application Receipt Index and Active Selection Design

Status: design only. No runtime behavior is changed by this document.

## Goals
- Preserve every existing `application-install.receipt` and every APO transaction receipt byte-for-byte.
- Support multiple immutable application receipt generations without overwriting a prior receipt.
- Select one active application generation through a separately authenticated pointer.
- Keep application file publication independent from APO state and APO receipt ownership.
- Fail closed when receipt history, pointer state, transaction evidence, or component lineage is ambiguous.

## Storage model
- Keep the current root-level `application-install.receipt` as the legacy Schema 1/2 compatibility location; never rename, replace, or delete it during migration.
- Store future immutable application receipts under `ProgramData\\MicBridgeAPO\\ApplicationReceipts\\<ApplicationTransactionId>\\receipt.bin`.
- Each receipt is machine-bound with DPAPI LocalMachine and path-specific entropy; its payload records the canonical store path, product identity, schema, application transaction ID, release manifest digest, signer, component binding, and exact application file hashes.
- Store a separately protected active pointer at `ProgramData\\MicBridgeAPO\\ApplicationReceipts\\active.pointer`. The pointer contains only the selected receipt relative path, receipt SHA-256, application transaction ID, release ID, and pointer generation.
- Pointer writes use create-new temporary files, restrictive ACLs, flush-to-disk, atomic same-volume replacement, and a monotonic generation check. Never overwrite a receipt generation.

## Validation and selection
1. Validate the store directory and every ancestor against reparse points and unsafe ACLs.
2. Enumerate candidate receipts without changing them. A malformed, unreadable, duplicate-ID, or machine-unbound candidate is preserved and reported as ambiguous; it is not silently skipped.
3. Verify DPAPI integrity, payload schema, canonical path binding, release manifest signature and digest, component manifest signature and digest, component ID `MicBridgeAPO.Application`, shared ReleaseId/InstallTransactionId, and every declared application file hash.
4. Verify the active pointer independently and require its receipt digest and transaction identity to match exactly one fully verified candidate.
5. If the pointer is absent, stale, duplicated, or ambiguous, do not guess the newest timestamp or highest version. Require a separately validated migration decision.
6. Treat receipt chronology and log correlation as diagnostic evidence only; never as proof that APO is absent, rolled back, or safe to modify.

## Migration from legacy root receipt
- Read and verify the existing root receipt using its existing path-bound entropy and Schema 1/2 rules.
- Do not move or rewrite the legacy receipt. Create a new store receipt only after verifying the original and the current signed component manifests; the new receipt is a distinct transaction and must not claim to be the original installation.
- Publish the active pointer only after the new receipt and all referenced files have been independently verified.
- Preserve all legacy APO receipts and transaction journals. An authenticated legacy application receipt does not authorize APO cleanup or prove APO state.
- If any existing APO receipt, rollback journal, registry evidence, endpoint state, or ownership record is ambiguous, application-only update remains blocked until the APO-specific audit resolves it.

## Update transaction ordering
1. Preflight all application receipt candidates, active pointer, release envelope, component manifests, and APO boundary evidence.
2. Build an application-only file plan from the signed Application component manifest. Reject any path overlapping APO-owned paths or reserved provenance files.
3. Stage and hash-verify the application component only.
4. Publish through the existing `MicBridge.ApplicationFileTransaction.psm1` journal and rollback mechanism.
5. Verify the new application component manifest and all files after publication.
6. Create a new immutable application receipt generation.
7. Atomically advance the active pointer as the final commit point.
8. If any step before pointer publication fails, restore the prior application files and leave the previous pointer unchanged. If pointer publication outcome is uncertain, stop and reconcile by exact hashes and journal evidence; never guess.

## Explicit non-goals
- No application removal workflow.
- No modification or deletion of APO receipts, APO transaction journals, registry values, endpoint configuration, or APO binaries.
- No inference that a receipt's existence alone means APO is currently installed.
- No automatic adoption of legacy receipts based only on version order, timestamps, or log messages.
- No changes to `install.ps1`, `uninstall.ps1`, or the existing Schema 1/2 receipt format in this design step.

## Required tests before implementation
- Legacy Schema 1 and Schema 2 receipts remain readable at their original path.
- Multiple immutable receipt generations coexist and cannot overwrite one another.
- Pointer tampering, stale digest, stale generation, duplicate IDs, path traversal, reparse points, bad ACLs, DPAPI failure, and signer mismatch all fail closed.
- A valid pointer selects exactly one fully verified receipt; absent or ambiguous pointer selects none.
- Application file update cannot touch APO-scoped files or any APO receipt/journal.
- Crash injection before and after pointer publication proves deterministic recovery and preserves the prior active generation.
- Rollback restores application files and leaves all APO state byte-for-byte unchanged.
