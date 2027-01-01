# Baseline Reduction and Recovery Alignment Worklog

Branch: `diagnostics/apo-warning-forwarding-20261228`

Starting commit reviewed: `e8b61cb10c6137ff889ce73a557d6e881cab5a86`

Purpose: reduce the immutable endpoint Baseline to the minimum original state MicBridge must restore, while preserving the Recovery guarantees and protecting Registry data created or changed by Windows and other APO vendors. This work must be completed and validated by GitHub Actions before the first practical Windows installation test.

## Operating constraints

- Keep all work on the existing branch; do not create a branch or rewrite history.
- Use GitHub Actions only. Do not run local builds.
- Make one small, reviewable change at a time and wait for all required jobs before proceeding.
- Before changing a file, fetch its current content and blob SHA from this branch; use that SHA for the update.
- Do not modify APO/DLL, APOProcess, audio processing, or UI.
- Do not use LocalAppData.
- Do not add legacy MBEPB001–006 compatibility unless a concrete deployment requirement is raised. The intended clean-start format may be replaced.
- Never weaken tests to obtain a green build.
- Do not delete pending Journal records, temporary keys, or markers after a failed or incomplete restore.
- Never overwrite or delete third-party Registry values or subkeys. No recursive deletion.
- Keep Baseline immutable: first capture wins; Attach, Detach, and Recovery must not replace it.

## Review findings at the starting commit

### Current Baseline format and duplication

The Windows store writes format marker `MBEPB006`. Its payload includes:

1. `fx_key_existed`.
2. Parent endpoint security descriptor (`device_key_security`).
3. FxProperties root security descriptor (`fx_key_security`).
4. Three separately stored optional values: `endpoint_effect`, `association`, and `composite_fx`.
5. A complete direct-root value inventory (`fx_values`) with `fx_values_captured`.
6. A complete recursive FxProperties tree (`registry_tree`), including every descendant's path, Class, Owner/Group/DACL, and all values with native types and raw bytes.

The root values and root security are duplicated: the tree's empty-relative-path root stores the same root values and root security represented by `fx_values` and `fx_key_security`. The three named optional values can also overlap with the full root inventory. This is materially more data than a narrow endpoint rollback needs.

The serialization layer permits up to 256 tree keys and 16,384 values per tree node, and stores the entire recursive snapshot. The existing baseline-store test deliberately proves preservation of unrelated vendor values and nested vendor keys. That test currently codifies the broad snapshot design; it must be replaced by tests for the agreed minimal contract, not simply deleted.

### Recovery coupling that prevents a safe serializer-only reduction

Recovery currently depends on the full tree:

- `IEndpointTemporaryKeyLease::PopulateAndValidate` accepts an `EndpointRegistryTreeSnapshot`.
- The Windows temporary-key lease populates and validates every saved node, including Class, security descriptors, value names, native types, and raw bytes.
- Recovery's `TemporaryKeyPublished` and `BaselineKeyRestored` paths load the Baseline tree and validate it through the lease before advancing/completing the Journal.
- The temporary key is atomically renamed into the live FxProperties name. This replaces the whole key object, not merely the MicBridge-owned root values.

Therefore, removing tree data from the file alone would break Recovery, and retaining a full tree in a smaller wrapper would not satisfy the data-minimization goal. The Recovery algorithm and its durable stages must be aligned with the reduced restore scope before the tree is removed.

### Existing Detach behavior relevant to the target design

- Detach already takes a fresh read-only snapshot of the live FxProperties tree immediately before its changes and compares unowned values after restoration. This is the right direction for protecting third-party changes made after Attach.
- It restores the Association only when the live value still matches the value MicBridge installed.
- It edits CompositeFX conflict-aware, removing/restoring only MicBridge's CLSID while retaining other entries.
- It intentionally leaves the legacy EndpointEffect value untouched.
- When FxProperties did not exist in the original Baseline, it removes the key only if empty and verifies absence. A non-empty key is preserved and reported incomplete.
- It restores the parent ACL and, only when the child originally existed, the child ACL.
- Its current final verification is focused on Association/CompositeFX and key existence; it does not prove every baseline root value was restored independently of the complete-tree inventory.

These behaviors must remain safe. In particular, the live pre-Detach inventory is a protection/verification snapshot, not a historical Baseline to be serialized and replayed.

## Target Baseline contract (provisional until PBR-01 proves every write site)

The reduced immutable Baseline should contain only:

- Original FxProperties existence state.
- Original endpoint-parent Owner/Group/DACL, because Attach changes the parent security.
- Original FxProperties root Owner/Group/DACL only when FxProperties originally existed and MicBridge changes that ACL.
- Exact original state (presence/absence, native Registry type, and raw bytes) for each Registry value that production Attach actually changes. The current expected candidates are Association and CompositeFX; PBR-01 must prove this from every production write/delete call site.
- Only the smallest identity/version metadata needed to validate the Baseline file and endpoint association.

Do not retain a full vendor subtree, nested Class values, nested ACLs, or unrelated root values merely to reconstruct a historical copy. Do not retain a separate `fx_values` inventory if the managed-value records already represent the exact values MicBridge changes. Do not retain `endpoint_effect` merely because it exists in the old structure: current Detach explicitly leaves it untouched, so its production write sites must be audited before deciding whether it belongs.

A fresh live Registry inventory may still be used during Detach/Recovery to detect conflicts and protect external data. It must not be persisted as the immutable Baseline or copied over live third-party state.

## Execution plan and acceptance gates

### PBR-00 — Recovery/Baseline audit and plan (complete)

- Read the current Baseline schema and MBEPB006 serializer.
- Read the Recovery planner, executor, Restorer, Windows temporary-key lease, and existing Baseline/Journal integration tests.
- Identify duplicated state and all Recovery paths that depend on the recursive tree.
- Record the proposed scope and execution gates in this file.

Acceptance: this review is documented; no production code changed.

### PBR-01 — Prove the exact MicBridge Registry write-set

- Trace every Attach, Detach, rollback, and Recovery call to Registry WriteValue/DeleteValue, key creation/removal, and security changes.
- Distinguish values MicBridge owns/changes from values it merely reads or observes.
- Confirm whether EndpointEffect is ever written/deleted in the current clean production path.
- Confirm whether Association and CompositeFX are the only root values that need immutable original snapshots.
- Record each operation's precondition, conflict policy, and required original value state.
- Identify whether the parent and existing FxProperties child ACLs are both changed and therefore both need snapshots.

Acceptance: a reviewed write-set table in this log, with source paths and tests for every retained Baseline field. No field is removed based on naming assumptions.

### PBR-02 — Define the minimal Baseline data model and serialization contract

- Replace the broad snapshot model with an explicit collection/structure of managed Registry values (name, presence, native type, raw bytes, and decoded form only where required by conflict-aware CompositeFX logic).
- Keep the original key-existence bit and only the security descriptors proven necessary by PBR-01.
- Remove duplicate representations of the same root values/security.
- Define strict format validation: endpoint identity, bounds, duplicate value names, unsupported types, malformed raw payloads, and required-field presence all fail closed.
- Preserve first-capture-wins and atomic no-replace file publication.
- Choose a new clean-start format marker. Do not silently interpret MBEPB006 bytes as the new format and do not add legacy migration without an explicit requirement.

Acceptance: schema tests prove exact round-trip of the minimal fields, rejection of malformed/oversized/duplicate data, and immutable SaveIfAbsent behavior.

### PBR-03 — Redesign Recovery around the minimal restore scope

This is the critical safety stage. Do not merely change the serializer.

- Reassess each durable stage and its meaning for both original states: FxProperties absent and FxProperties present.
- For an originally existing FxProperties key, restore only MicBridge-managed root values in place, using the original saved values and the same conflict rules as Detach. Do not replace the whole key and do not replay a saved vendor subtree.
- For an originally absent FxProperties key, remove only a MicBridge-created key that is verified empty; preserve any external values/subkeys and report incomplete rather than deleting them.
- Preserve the parent and applicable child ACL restoration, with preflight and verification before durable completion.
- Rework or remove temporary-key population/publication stages if they are no longer semantically necessary. A stage may not remain in the Journal merely as a vestige of the old full-tree replacement design.
- Keep Journal transitions monotonic and identity-bound (EndpointId + OperationId + Kind + expected Stage); recovery after restart must resume the original operation.
- Keep fail-closed behavior for unknown stage/kind, invalid inventory, missing/invalid Baseline, and any ambiguous external replacement.
- Complete the Journal only after the minimal required Registry state and ACLs have been read back and verified. Preserve pending Journal state on any failure.
- Keep orphan marker cleanup only if the revised design still needs a marker; otherwise remove the marker mechanism with explicit crash/restart reasoning and tests, not as incidental cleanup.

Acceptance: a documented state-transition table for Attach and Detach across every remaining stage; no Recovery path depends on the removed recursive Baseline tree; external data is never overwritten.

### PBR-04 — Update production Registry adapter and Baseline store

- Implement the minimal capture/read/write/restore contract.
- Ensure capture records only original state for values actually changed by MicBridge.
- Ensure Restore/Recovery do not enumerate a full historical vendor tree as a prerequisite for reconstructing it.
- Keep current live-state checks that protect third-party changes.
- Keep all Registry operations handle-safe and fail-closed; do not introduce recursive deletion or key replacement that discards external data.
- Ensure failed writes/verification leave the durable Journal pending.

Acceptance: production adapters satisfy the new interfaces and targeted Windows Registry tests prove the minimal contract.

### PBR-05 — Replace broad Baseline tests with safety-focused regression coverage

Required cases include:

- FxProperties originally absent; Attach-created empty key is removed and verified absent.
- FxProperties originally absent; a third party adds a value or subkey; Detach/Recovery preserves it and remains incomplete/pending as appropriate.
- FxProperties originally present; Association absent/present and exact native type/raw bytes are restored.
- FxProperties originally present; CompositeFX is restored conflict-aware without deleting third-party CLSIDs added after Attach.
- EndpointEffect and unrelated vendor root values remain untouched.
- Vendor nested subkeys, their Class, ACLs, and raw values are never reconstructed from Baseline or overwritten by Recovery.
- Parent and original child Owner/Group/DACL are restored exactly where applicable.
- First Baseline capture remains immutable across repeated Attach/Detach/recovery attempts.
- Crash/failure injection before and after each durable stage; process restart retries with the same OperationId and reaches a verified terminal state.
- Corrupt/truncated Baseline or Journal fails closed before unsafe Registry mutation.
- No Journal completion before read-back verification; no Journal deletion after failed restore.
- Preserve the existing ACL/ownership regression assertions and all unrelated test suites.

Acceptance: no old safety assertion is weakened; new tests prove both minimal storage and external-data preservation.

### PBR-06 — Integration matrix and regression audit

- Update the production Recovery integration matrix for every remaining Kind/Stage and both FxProperties original-existence states.
- Exercise real FileEndpointOperationJournal and EndpointRecoveryEngine/Executor with deterministic Registry/Baseline adapters.
- Recreate objects between attempts to model process restart.
- Verify value names, native types, raw bytes, key existence, ACLs, pending Journal state, and external-data preservation.
- Compare the old and new test inventories; preserve all unrelated tests and assertions.
- Review all call sites for obsolete tree snapshot, temporary-key, marker, and legacy value fields.

Acceptance: full integration matrix passes; no stale field or stage remains unintentionally referenced.

### PBR-07 — GitHub Actions verification and closure

- Run the existing `clean-architecture-build` workflow on this branch.
- Review every required job and CTest result; investigate failures from logs before making a narrow fix.
- Record workflow run ID, commit SHA, job IDs, and test counts here.
- Update the recovery-separation worklog with a link/reference to this Baseline-reduction log and its final status.
- Only after PBR-07 is green may the project proceed to the practical Windows test.

Acceptance: all required Actions jobs succeed on the exact final commit; this log records evidence and no unresolved Recovery/Baseline issue remains.

## Progress ledger

| Phase | Status | Evidence / notes |
|---|---|---|
| PBR-00 Audit and plan | COMPLETE | Reviewed MBEPB006, Baseline model/store, Restorer, Recovery planner/executor, Windows Registry adapter contract, and Baseline/Journal tests at `e8b61cb10c6137ff889ce73a557d6e881cab5a86`. |
| PBR-01 Exact Registry write-set | NOT STARTED | Must prove each retained field from production write sites. |
| PBR-02 Minimal schema | NOT STARTED | No schema or serializer changes yet. |
| PBR-03 Recovery redesign | NOT STARTED | Must be designed before removing tree fields. |
| PBR-04 Production adapter/store | NOT STARTED | Depends on PBR-01 through PBR-03. |
| PBR-05 Focused regression tests | NOT STARTED | No existing assertions may be weakened. |
| PBR-06 Integration/regression audit | NOT STARTED | Includes crash/restart and external-data cases. |
| PBR-07 Actions and closure | NOT STARTED | Must pass before Windows practical testing. |

## Current stop point

Only the review and plan are complete. No production code, tests, Baseline files, Journal behavior, APO/DLL, APOProcess, audio path, or UI have been changed by this phase. The next authorized implementation step is PBR-01: trace the exact production Registry write-set and document it before changing the Baseline model.
