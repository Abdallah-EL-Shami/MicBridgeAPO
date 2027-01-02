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
| PBR-01 Exact Registry write-set | COMPLETE | Source audit of Attach/Detach/Recovery and Windows Registry adapter; see the source-backed table and safety note below. |
| PBR-02 Minimal schema | NOT STARTED | No schema or serializer changes yet. |
| PBR-03 Recovery redesign | NOT STARTED | Must be designed before removing tree fields. |
| PBR-04 Production adapter/store | NOT STARTED | Depends on PBR-01 through PBR-03. |
| PBR-05 Focused regression tests | NOT STARTED | No existing assertions may be weakened. |
| PBR-06 Integration/regression audit | NOT STARTED | Includes crash/restart and external-data cases. |
| PBR-07 Actions and closure | NOT STARTED | Must pass before Windows practical testing. |

## Current stop point

PBR-00 and PBR-01 are complete. No production code or tests have been changed by this phase. The next implementation work is PBR-02/PBR-03 together: define the minimal Baseline contract and its Recovery-compatible use before removing any old fields.


## Recovery-preservation design rule (approved execution constraint)

The existing Recovery architecture is a success criterion and must be preserved unless a test-backed proof requires a change. In particular:

- Keep the independent Recovery Engine, pure Planner, Executor and Restorer separation.
- Keep the existing durable operation identity (EndpointId + OperationId + Kind + Stage), monotonic Journal compare-and-swap transitions, and exact composite-identity completion.
- Keep the five durable stages and their current order initially: IntentPersisted, TemporaryKeyCreated, TemporaryKeyValidated, TemporaryKeyPublished, BaselineKeyRestored. Do not remove or rename a stage merely because the Baseline becomes smaller.
- Keep the temporary-key ownership marker, validated handle lease, same-handle population/verification, atomic no-replace rename publication, and post-Complete marker cleanup. Any later removal requires a separate crash/restart proof and full integration coverage.
- For the exceptional Recovery case where the original FxProperties key existed but is now absent, the temporary key should be reconstructed from only the minimal state required by MicBridge's rollback contract (managed root values plus the original child security descriptor, and any narrowly justified read-only seed). Do not recreate vendor descendants or arbitrary root values from historical Baseline data.
- If FxProperties currently exists, restore managed values in place using the current conflict-aware Restorer; do not publish a replacement over a live key.
- A live Registry snapshot may still be captured immediately before Detach/Recovery as an ephemeral comparison/protection input. It is not Baseline and must never be replayed as historical state.
- If a third party creates the destination before publication, atomic publication must fail without replacement; retain the pending Journal and temporary transaction for safe retry/diagnosis.

### PBR-01 detailed write-set findings

- Attach's only direct Registry value writes are Association and CompositeFX. Detach restores/deletes those same two values only under its existing conflict rules.
- EndpointEffect is read as a fallback seed when CompositeFX is absent; the clean Attach/Detach path does not write or delete it. It is a narrowly scoped dependency, not a managed value. PBR-02 must retain it only if needed for the case where an originally existing FxProperties key disappears and must be reconstructed; it must never be treated as a value to overwrite during ordinary Detach.
- Other FxProperties root values and all nested vendor keys are not written by Attach/Detach. They must leave the immutable Baseline.
- Parent endpoint security is changed by Attach and restored by Detach. The child FxProperties security is independently changed/restored when that key existed originally.
- Original FxProperties existence is required to distinguish whether Detach removes an empty MicBridge-created key or preserves a key that was originally present.
- Critical unsafe replay found: when an originally-present FxProperties key is missing during Attach reconciliation, PrepareAttachSecurity currently recreates it and replays every value in baseline.fx_values. Once Baseline is reduced, this must be replaced with a narrowly scoped restore of only the proven required state; never retain the full vendor value inventory to preserve this old replay behavior.

PBR-01 source review covered `clean/src/device/endpoint_binding_manager.cpp`, `clean/src/device/endpoint_baseline_restorer.cpp`, `clean/src/device/endpoint_recovery_executor.cpp`, `clean/src/platform/windows/endpoint_baseline_store.cpp`, and `clean/src/platform/windows/windows_endpoint_registry.cpp`.


## PBR-02/PBR-03 design decision: preserve Recovery's durable protocol

The Recovery planner maps each existing durable stage to a distinct action. The Baseline reduction will preserve these stage names, order, identity checks, and journal semantics. Only the temporary payload contract changes from a complete historical vendor tree to a minimal restore image.

| Durable stage | Existing responsibility to preserve | Reduced-Baseline behavior |
|---|---|---|
| IntentPersisted | Original typed intent is durable before Registry mutation. | Load and validate the minimal immutable Baseline. If original FxProperties existed and is missing, begin the same temporary-key transaction. If it exists, use in-place conflict-aware restore. If originally absent, use the existing absent-key restore path. |
| TemporaryKeyCreated | A transaction key and independent ownership marker exist; Journal records creation. | Populate only the original FxProperties root key metadata/security and the minimal managed values needed to reconstruct the original key. No vendor descendants or unrelated values are copied. Population remains idempotent and validates through retained handles. |
| TemporaryKeyValidated | The temporary key has been completely populated and read back. | Verify exact managed value names/presence/native types/raw bytes, original child security descriptor, expected key Class policy, and marker identity through the same retained handles. Then advance by the existing CAS transition. |
| TemporaryKeyPublished | Atomic no-replace rename has published the validated key. | Re-open/validate the published key under the existing operation identity and verify the minimal restore image read-only. Do not overwrite a destination created by another party. |
| BaselineKeyRestored | Original restore image is verified; marker remains until Journal completion. | Verify the final key existence, managed values, and required ACLs; preserve the marker until exact EndpointId + OperationId + Kind + Stage completion. |
| Journal Complete | Exact typed record is removed/completed only after verification. | Keep current ordering and composite-identity completion. Marker cleanup remains a separate post-Complete idempotent action. |

### Recovery behavior by original FxProperties existence

| Original Baseline state | Live state at recovery | Required behavior |
|---|---|---|
| FxProperties absent | Key absent | Restore/delete only MicBridge-managed values as applicable; verify key absent. No temporary replacement tree is needed. |
| FxProperties absent | Key exists and empty | Remove only through existing verified empty-key + ownership rules; if ownership cannot be proven, preserve and fail closed. |
| FxProperties absent | Key exists with external values/subkeys | Preserve all external content. Remove only MicBridge-owned values when their ownership/conflict preconditions hold; leave key present and Journal pending/incomplete if the original absent state cannot safely be re-established. |
| FxProperties present | Key exists | Restore Association/CompositeFX in place with the existing conflict-aware rules; leave unrelated root values, nested subkeys, Class, and vendor ACLs untouched. Restore original parent and child ACLs with existing preflight/readback requirements. |
| FxProperties present | Key absent | Use the existing five-stage temporary-key protocol, but construct only the minimal original root restore image. Never replay the full historical vendor inventory. If a third party wins the destination race, do not replace it; keep Journal pending. |

### Minimal payload decision to carry into implementation

The candidate MBEPB007 payload is:

1. Format/version marker and endpoint identity binding (the endpoint remains bound by its per-endpoint file path and must also be validated by the store contract).
2. Original FxProperties existence bit.
3. Original endpoint-parent self-relative security descriptor (Owner/Group/DACL).
4. Original FxProperties root self-relative security descriptor only if the key originally existed.
5. Two managed value records, Association and CompositeFX. Each record explicitly encodes presence/absence, native Registry type, and exact original raw bytes; decoded text/MULTI_SZ entries are validated derived data, not a second independent copy.
6. EndpointEffect as a read-only seed only if the Attach fallback contract still requires it. It is not restored or written. Before implementing, tests must prove the fallback case can be handled safely from live CompositeFX or a minimal seed; do not retain the field by default without that proof.

The payload excludes fx_values, registry_tree, all nested keys/values/Class/ACLs, and duplicate standalone copies of managed values. Baseline remains first-capture-wins and atomically published without replacement. MBEPB006 is not silently migrated: the current clean-start product policy permits a new format, but an existing MBEPB006 file must fail closed with a clear diagnostic rather than be mistaken for the new schema.

### Critical implementation ordering

1. Add a typed minimal restore-image abstraction and focused codec tests without deleting the old production fields or changing Recovery behavior.
2. Add a new codec format and round-trip/invalid-input/first-writer-wins tests while the old code path remains selectable only in tests. Do not write mixed-format production files.
3. Add a Recovery population adapter for the minimal image behind a separate interface; preserve all five Journal stages and marker/lease contracts.
4. Prove the temporary-key image is minimal and idempotent with injected failure before/after each managed value and after ACL application.
5. Change the production Baseline capture/store and Attach missing-key reconciliation to use only managed values; eliminate full-root replay.
6. Switch Recovery to the new minimal image only after adapter tests pass; then remove obsolete tree fields and old codec in a separate cleanup step.
7. Run the existing P-09 integration matrix plus expanded absent/present-key scenarios and compare all prior regression assertions.

No implementation step may combine schema deletion, Recovery stage changes, and Registry adapter behavior in one commit. Each is separately reviewable and gated by GitHub Actions.

## Latest Actions baseline

- clean-architecture-build #982 completed successfully on the plan commit b8ad5420908ba28424616165107d5d410d4d6760.
- This is the pre-implementation baseline. The subsequent worklog-only commit does not alter production code or tests.


## Actions checkpoint: #983–#985

- #983 (run `53179710334`, commit `4cd778260d6d26b9e89b7d1a2a1156d1bf1af4c2`) failed in both `portable-core` and `windows-apo-release`. Both failures were the existing `micbridge_endpoint_operation_journal_tests` case: `startup recovery detaches interrupted attach` and the dependent `successful recovery clears durable journal`. All preceding tests in those jobs passed. This failure occurred on a worklog-only commit, before the additive restore-image code.
- #984 (run `53180060770`, commit `a62dd12c4f79dec023f216ccbc0e7f21bcff255a`) succeeded.
- #985 (run `53180343223`, commit `b2e18e5cf078bc9247379804a15359bd4d2bf57e`) succeeded after the additive type declaration. Jobs: `windows-apo-release` `164682399324`; `portable-core` `164682399591`.
- Because #983 failed before any production change and the next two consecutive runs passed the same Journal test, this is recorded as an intermittent existing Recovery test failure, not as evidence to change Recovery. No test assertion was weakened and no Recovery code was changed to make the later runs pass.

## PBR-02 progress

- Added the additive `EndpointBaselineRestoreImage` type in `clean/src/device/endpoint_binding_manager.h` at commit `b2e18e5cf078bc9247379804a15359bd4d2bf57e`.
- This type is not serialized or consumed by production code yet. MBEPB006 remains the active format and Recovery still consumes the existing full-tree Baseline.
- Next narrow step: add a pure, tested projection/validation contract from the current captured Baseline to the minimal restore image. This proves that the intended reduced payload can be derived without mutating the original Baseline or Recovery. Keep EndpointEffect only as a read-only candidate seed pending the explicit fallback test.


## User-approved Baseline minimization invariants (2027-01-01)

The following constraints are mandatory acceptance criteria for every remaining PBR phase:

1. Recovery must consume only the original-state data it actually needs. If a Baseline field is not read by any production Attach/Detach/rollback/Recovery path, nor required to validate a retained safety invariant, it is not justified merely because it was present in the old snapshot.
2. Before removing any field, audit every production reader and writer, including exceptional recovery branches, retry/restart paths, temporary-key construction, Attach reconciliation, and Detach conflict protection. Record the exact call site and why the field is or is not required.
3. Removing redundant or unused Baseline data must not alter Recovery's externally observable guarantees: original MicBridge-managed values and required ACLs are restored and verified; third-party values/subkeys are never overwritten or deleted; ambiguous states fail closed; pending Journal/temporary transaction state is retained after failure; restart and retry resume the original OperationId and Kind.
4. A fresh live Registry inventory used only to detect/protect third-party changes is ephemeral protection input. It must not be confused with immutable historical Baseline data or replayed as the original state.
5. Keep exact native Registry type and raw bytes for values whose exact original representation is part of the restore contract. Preserve conflict-aware semantics for CompositeFX; do not blindly replay stale MULTI_SZ bytes after editing entries.
6. Do not change a Recovery stage, identity check, marker, lease, or atomic publication guarantee simply to make Baseline smaller. Conversely, do not retain historical data or a whole-tree replacement mechanism solely because an old implementation consumed it: first prove whether the behavior is still required, then preserve the guarantee with the narrowest safe implementation and crash/restart tests.
7. Every deletion is gated by proof that all Recovery paths remain functional with the reduced data. No serializer-only deletion, no weakened assertions, and no Windows practical test before all PBR phases and Actions pass.

## Second Recovery dependency audit (2027-01-01)

This audit re-read the current branch implementations of `EndpointRecoveryExecutor`, `EndpointBaselineRestorer`, `EndpointBindingManager`, `FileEndpointOperationJournal`, `ReadBaseline`, and the current Journal tests. It is an implementation-level audit, not yet a code change.

### Confirmed Baseline consumers

- `device_key_security`: required. Attach changes parent security; Detach/Recovery validates, preflights, restores, and verifies it.
- `fx_key_security`: required only when the original FxProperties key existed. It is independently restored after the parent ACL.
- `fx_key_existed`: required to choose between restoring an originally-present key and removing only an empty MicBridge-created key when it was originally absent.
- `association`: required exact original presence/value for conflict-aware restore of the Association root value.
- `composite_fx`: required original value/presence and decoded entries for conflict-aware removal/restoration of MicBridge's CLSID while preserving vendor entries. Exact serialized raw bytes can be reused only when the list is unchanged; edited MULTI_SZ must be re-encoded.
- `endpoint_effect`: read-only fallback seed used by Attach's CompositeFX construction when CompositeFX is absent. It is not a value Detach restores. Its necessity in the reduced format must be limited to the exceptional path where the original FxProperties key is missing and Attach/Recovery needs a seed; do not classify it as a managed value.
- `registry_tree`: current code consumes it in temporary-key population/validation for the exceptional case where the original FxProperties key existed but is now absent. Current executor validates the complete tree at TemporaryKeyCreated/Validated/Published/BaselineKeyRestored. Current Restorer also captures a fresh live tree immediately before Detach and compares unowned values after Detach; that live snapshot is ephemeral and is not the immutable Baseline.
- `fx_values` / `fx_values_captured`: the current Restorer checks the captured flag, and Attach reconciliation currently replays the entire saved root-value inventory when it recreates an originally-existing FxProperties key. The full inventory is not part of the desired managed-value restore contract. This is a legacy coupling that must be removed by replacing replay with a narrow reconstruction of only the required managed values and original child ACL, with a justified minimal seed if needed. Do not remove the fields until that reader/replay path has been safely rewritten and tested.

### Confirmed behavior that must remain

- If the original FxProperties key is present, ordinary Detach/Recovery restores Association and CompositeFX in place with conflict-aware rules; it does not need to reconstruct vendor descendants from Baseline.
- If the original FxProperties key was absent, Detach removes the key only when empty and verifies absence. Any external value/subkey prevents deletion and leaves the operation incomplete.
- Detach takes a fresh live tree snapshot to detect changes to unowned values. This protects current third-party data; it is not a reason to store a full historical tree in Baseline.
- If the original FxProperties key existed but is now absent, the current exceptional path reconstructs and publishes a whole historical tree. That is the principal reason the current Recovery executor still requires `registry_tree`. This path is not equivalent to ordinary in-place restoration and must be redesigned/tested before the recursive tree can be removed.
- The temporary-key protocol currently has meaningful crash boundaries and ownership/atomic-publication protections, but its whole-tree payload is coupled to the old broad Baseline. Preserve the safety guarantees while proving whether the same stages and lease are still needed for a minimal managed-state reconstruction. Do not remove them by assumption.

### Current PBR design consequence

The minimal Baseline cannot be achieved by deleting `registry_tree` and `fx_values` from serialization alone. First isolate the exceptional missing-key reconstruction contract. The likely minimal payload is original key existence, parent ACL, original child ACL when applicable, Association, CompositeFX, and a narrowly justified EndpointEffect seed only if the exceptional recovery path demonstrably needs it. No unrelated root values or vendor descendants should be restored from historical Baseline.

The next code task is to inspect and resolve the #986 Journal test failure before changing the Baseline consumers. The audit does not authorize changing Journal semantics or relaxing its tests.

## #986 Actions checkpoint and investigation hold

- Run: `53180891113`; branch head at the time of review: `601e60bd1bb05cf144cb7f8d4bb36a9dee3ddf30`.
- `windows-apo-release` passed; `portable-core` failed, including on the targeted rerun.
- The reported final Journal assertions concern typed completion of a persisted Detach intent after recreating the Journal object, pending-record removal, and fail-closed completion after the record is gone.
- Source review confirms the typed `Complete(endpoint, OperationId, Kind, Stage)` implementation checks the persisted composite identity and then retires the exact opened journal file object without replacement. It currently accepts valid persisted stages including `IntentPersisted`; therefore the test's expectation is not disproven by the implementation contract alone.
- The precise failure cause is still unconfirmed. Do not change the test or implementation until the #986 rerun log identifies whether failure occurs during record validation, mutex acquisition, retirement-path collision/rename, or pending enumeration. Keep PBR-02 production changes paused until this is resolved.

## Updated progress note

The second Recovery audit is complete and recorded above. No production code or tests were changed during this audit. The new user-approved minimization invariants apply to PBR-02 through PBR-07. Current next action: obtain the exact #986 rerun diagnostic and resolve that Journal failure with a narrow regression test; then proceed with the exceptional missing-FxProperties Recovery redesign before deleting any broad Baseline field.


## #986 failure-log refinement and diagnostic-only commit

The two attempts of run `53180891113` both failed the same Journal test, but at different points in the test executable:
- Attempt 1 exposed a separate earlier Attach/Detach-retry fixture failure (initial Attach returned RegistryFailure, leaving a pending record); this cascaded into ACL retry assertions.
- Attempt 2 passed all earlier cases and failed only the final typed-completion fixture. The three assertions are all consequences of `Complete(endpoint, OperationId, Kind, Stage)` returning false: the pending record remains, and the follow-up identity-only completion correctly cannot prove the retired operation.
- The implementation validates endpoint, OperationId, Kind and exact persisted Stage, then retires the exact opened journal file using a no-replace rename. The test starts from a freshly-created typed Detach intent at IntentPersisted. The implementation currently allows this valid stage, so neither changing the expected stage nor weakening the test is justified by current evidence.
- Existing logs do not reveal whether the false return occurs at mutex acquisition, argument validation, path resolution, file open, persisted identity comparison, or tombstone retirement. A narrow diagnostic-only change was committed as `2836bc07e4faef59cd51b1a336fc96535fe52813` to emit the failing boundary and Win32 error for the typed Complete early-return paths. No completion semantics were changed.
- Next: inspect the Actions result for that commit. Use the new boundary diagnostic to fix only the proven cause. The earlier attempt-1 Attach fixture remains a separate intermittent failure and must be retained in the investigation if it recurs.


## Actions recovery checkpoint after #987 (2027-01-01)

- #987 (`53182874281`, commit `cb0ba2177d88f2d7171fc6b1aa073c8d3ca59fc8`) failed only on `windows-apo-release`; `portable-core` passed. The Windows Journal suite failed at the detach-retry fixture's initial Attach (`result=3`, pending journal present, Baseline present, CompositeFX inventory count=2). This is an intermittent setup/registry transaction failure; it does not establish a Baseline-minimization regression.
- #988 (`53183131978`) succeeded on rerun attempt 2; both `portable-core` and `windows-apo-release` passed. Attempt 1 had failed the Windows Journal suite on the same detach-retry setup path, while portable-core passed.
- #989 (`53183361068`, commit `6579ab099a254481b791d712f620b643ca024e9b`) passed both jobs on the first attempt. Windows CTest reported 16/16 passing; portable-core passed. This is the second consecutive successful full workflow result after #987 (counting #988's successful rerun and #989's clean run).
- The #987/#988 first-attempt failures and #986 history remain documented as intermittent Windows Journal/registry fixture failures. They are not to be deleted from the record or treated as proof of a fixed root cause.
- The diagnostic-only typed Journal completion instrumentation remains in place. No Journal completion semantics or Recovery guarantees were changed. With #989 clean, the PBR work may proceed in small, isolated steps, but the first implementation change must still be gated by the exact Recovery dependency map above and its own full Actions run.

## PBR-02 continuation gate

Before changing serialization or deleting broad Baseline fields:
1. Specify the exceptional original-key-existed / current-FxProperties-missing recovery path as an explicit state transition and data contract.
2. Replace the broad historical-tree replay design with a minimal, deterministic reconstruction contract that restores only MicBridge-managed root values and required original ACLs; preserve unrelated live descendants/values by refusing destructive replacement where they exist.
3. Keep temporary-key ownership, lease, identity validation, atomic no-replace publication, Journal intent persistence, and retry/restart semantics unchanged unless tests prove a narrower implementation is equally safe.
4. Add tests for empty destination, externally-created destination, vendor child/value preservation, interrupted population, invalid/incomplete baseline, publish collision, and retry with the same OperationId.
5. Only after the new recovery path is proven may `registry_tree` / `fx_values` be removed from the new Baseline format. Legacy MBEPB006 remains readable until a separately tested migration/clean-start decision is approved.


## PBR-02 implementation checkpoint — minimal reconstruction contract (2027-01-01)

- Confirmed latest full workflow #990 (`53183836357`) completed successfully on branch head `3f2aee84826f510d29dee9bf0cb7c096ca1995de`; both jobs passed.
- Re-read the current Recovery executor and Windows temporary-key adapter. The existing advanced path passes `baseline.registry_tree` through every construction, validation, publication, post-publication verification, finalization, and orphan-marker cleanup boundary. The Windows lease populates every historical descendant and every root/subkey value. Therefore the full tree remains a hard dependency until each of those call sites is migrated together.
- The immutable minimal restore image already introduced in PBR-02 contains: original FxProperties existence, parent security, original FxProperties security, original root Class, Association, CompositeFX, and optional read-only EndpointEffect seed. This is the candidate contract; no production path consumes it yet.
- Added an additive overload to `IEndpointTemporaryKeyLease::PopulateAndValidate(const EndpointBaselineRestoreImage&)`. The default implementation fails closed. Existing full-tree overload and all current Recovery behavior remain unchanged. Commit: `b616ccd44f46d18953d289ab5e1dc1c6cf8bfbd2`.
- This is an interface-only checkpoint, not completion of PBR-02 and not permission to remove `registry_tree` or `fx_values`. The next step is to implement the image-aware Windows lease population/verification with stable handles, while preserving marker identity, same OperationId, monotonic Journal stages, no-replace atomic publication, restart idempotence, and all conflict/fail-closed behavior.
- Required focused tests before migrating the executor: minimal image missing/invalid required ACL; root Class preservation; exact native type/raw bytes for Association and CompositeFX; no unrelated root values or descendants copied; external destination collision untouched; interrupted partial population retry; published image read-only verification; marker cleanup after typed Journal completion only.
- No Baseline fields have been deleted and no Journal/Recovery stage semantics have changed.


## PBR-02 — Windows minimal-image population implementation checkpoint (2027-01-01)

- #992 passed both jobs before this implementation work began.
- Implemented the new `WindowsEndpointTemporaryKeyLease::PopulateAndValidate(const EndpointBaselineRestoreImage&)` overload. It requires a captured/valid original FxProperties security descriptor and matching original root Class; writes only the optional Association and CompositeFX values with exact native type/raw bytes; applies and verifies original Owner/Group/DACL; and rejects any unexpected root values or descendants instead of deleting/overwriting them.
- The existing full-tree overload remains unchanged. The Recovery executor, create/open lease contracts, marker cleanup and Baseline serializer have not yet switched to the new image. No Baseline fields have been removed.
- Added `TestMinimalBaselineRestoreImagePopulatesOnlyManagedValues` to the Windows registry adapter tests. It verifies the two exact raw values and confirms the published root contains exactly those managed values and no descendants.
- Commits: Windows lease implementation `52b18279e52f16c2c7c814b7493f22d230a4741f`; validation portability follow-up `e4736c3b422972619e47beabfa8dadca9bc49e8e`; focused Windows adapter test `ce0d2bad9d1f62e8e751aad750d6958c35139bc3`.
- #993 passed after the first implementation commit, before the focused adapter test was added.
- #994 (attempt 1 and targeted Windows rerun attempt 2) and #995 failed in the existing `micbridge_endpoint_operation_journal_tests` around DACL/ACL retry postconditions; the new `micbridge_windows_endpoint_registry_tests` passed, including the minimal-image test. The failures do not identify the new minimal-image path as their cause because the Recovery executor is not yet routed through the new overload.
- A targeted rerun of the Windows job for #995 is currently in progress. Do not switch production Recovery callers or remove any Baseline fields until a clean full Actions run confirms the implementation/test checkpoint. Investigate the Journal/ACL retry failure separately and preserve all assertions.
- Next implementation step after green Actions: extend the temporary-key creation/open/marker verification contracts to use the minimal image's original Class and ACL, then route each Recovery stage through the image overload while keeping the stage sequence and OperationId unchanged. Only after every stage and restart/marker-cleanup path uses the image and passes regression tests may the full-tree and full-value inventories be removed from the new Baseline format.

## PBR-02 — Recovery executor switched to minimal restore image (2027-01-01)

- #996 completed successfully; both portable-core and windows-apo-release passed. This validates the previous adapter implementation and focused Windows adapter test.
- Added BuildEndpointBaselineRestoreImage and a root-only compatibility projection. The builder currently extracts only the original root Class from the legacy tree plus the already captured original root security and managed values. It does not copy historical descendants or unrelated root values into the image. The legacy tree is still the source of Class at this transitional point, so this is not yet removal of the serialized tree.
- Added image-based overloads for temporary-key create/open, typed marker removal and orphan marker cleanup to IEndpointRegistry and declared them on WindowsEndpointRegistry. The Windows adapter overloads validate the image and bridge to existing handle/marker routines through a root-only compatibility Baseline. The image-aware lease performs population and readback validation.
- Switched every advanced EndpointRecoveryExecutor temporary-key stage (create, populate, publish, published verification, BaselineKeyRestored verification and marker cleanup) to pass EndpointBaselineRestoreImage, not baseline.registry_tree. The durable five-stage sequence, original OperationId/Kind, Journal CAS transitions, marker lifetime and atomic no-replace publication are unchanged.
- Updated the binding fake lease/adapter to implement the image-based contract and ensure a captured original Class/security descriptor is available in its test fixture.
- Commits in this checkpoint: 255ea38929e110c8fc02ccc187734a05a2860ce8 (image-based interfaces and builder), 20b6ac54e88e7e068db66d591f32705b9c9d1d27 (marker cleanup overloads), a443165d35c8b7a09cfa5477104f9d66fbb0acf5 (Windows declarations), 31b40f73c4c1c548f7215b4ef598c813d16c6c24 (root-only compatibility projection), 2738b67f64d665ccd1113028b90e7194c3be58e5 (Windows image overloads), d7e68b6a2a2067d118486474aac20120e518a4de (Recovery executor migration), d00e3721983d8b94d85a93f997fce68be9b16352 (binding fake adapter).
- Important limitation: the Windows image overloads still bridge to legacy Windows open/create/marker functions, which use the minimal root-only Baseline to validate the root Class and marker. This avoids full-tree population but does not yet remove the legacy Baseline serialization or all production registry_tree reads.
- The durable baseline capture still obtains the original Class via CaptureFxRegistryTree, and the builder still reads that tree. Next step must make root Class an explicit captured Baseline field, validate it independently, then make the new Baseline codec persist the compact restore image. Only after codec compatibility, migration policy, and all Recovery restart tests pass may registry_tree and fx_values be removed from the new format.
- Actions for this checkpoint have not yet run. Do not treat the code changes as validated until the full workflow passes. If the workflow fails, inspect exact failing test/job and fix the cause without weakening any assertions.

## PBR-02 — first executor integration validation and corrections (2027-01-01)

- #999 and #1000 failed at link time because the new WindowsEndpointRegistry image overload declarations had not yet been paired with their out-of-line definitions in the exact source revision used by those runs. The definitions were added in #1001's source commit, but #1001 still reported the same unresolved symbols; investigation showed that this build sequence overlapped several rapidly pushed commits. Treat those failures as real and retain them in history; do not count them as successful validation.
- #1002/#1003/#1004 reached tests and exposed that the Executor was building the restore image before checking whether the original FxProperties key was missing. This incorrectly diverted ordinary in-place restoration through an image builder that requires the missing-key reconstruction Class/security data. Corrected in commit 196e008a8474d62b6c1808fe1fb26f8b1fa84c94: ordinary restoration now checks the live key first and only builds the minimal image for the exceptional missing-key path.
- #1005 exposed that the production Recovery integration fake still implemented only the legacy full-tree lease/adapter contract. Added image-aware lease population and create/open/marker cleanup overloads to that test adapter in commit d5ccc8baeff3efc7095c602771381b1e43939461. This is a test adapter correction, not a reduction of assertions.
- #1005 also showed normal Detach tests failing before the executor path was reached; those failures were consistent with the premature image-builder issue and should be reassessed on the corrected commit.
- #1006 is the current full workflow for the latest test-adapter correction and is still running at the time of this update. No Baseline fields have been deleted. The advanced Recovery Executor now consumes EndpointBaselineRestoreImage, while the compact image builder still derives original root Class from the legacy registry_tree. Root Class must become an explicit captured/serialized field before the old tree can be removed.
- Next gate: obtain #1006's full result. If green, add direct assertions that the production Recovery integration path reconstructs only Association/CompositeFX and does not copy VendorBinary; test all five durable stages, both operation kinds, restart/retry, marker cleanup, collisions and incomplete image fail-closed. If red, diagnose the exact failing assertions and fix only the proven mismatch.
## PBR-02 — #1007 failure analysis and Recovery integration test corrections (2027-01-01)

- #1007 failed both jobs in CTest; compile/link completed. Exact failures: endpoint_binding_tests lines 554–576 (temporary key was never created, subsequent retries and Recovery failed) and endpoint_operation_journal_tests assertion that the completed Recovery restores the exact original Registry tree.
- Root cause in endpoint_binding_tests fixture: its Baseline fixture had a captured FxProperties tree/Class and child security, but omitted the newly required captured parent/device-key security descriptor and top-level FxProperties security descriptor. BuildEndpointBaselineRestoreImage correctly fails closed when either required original descriptor is absent. Completed the fixture with explicit, non-empty original descriptors; no production validation was weakened.
- Root cause in endpoint_operation_journal_tests: the production Recovery integration matrix still seeded temporary keys through the legacy full-tree overload and asserted that the complete historical tree (including VendorBinary) was recreated. That expectation conflicts with the approved minimal restore contract. Updated the fixture to include explicit Association and CompositeFX raw values alongside VendorBinary; matrix setup now uses EndpointBaselineRestoreImage for create/open/populate; final assertion verifies root identity and exact managed values only. VendorBinary must not be replayed into the reconstructed key.
- Added an image-aware HasPublishedBaseline assertion to distinguish the intended managed-value reconstruction from the legacy full-tree comparison. Existing legacy methods remain available for unrelated regression coverage.
- Commits: ce601059f6507d84abd5d7be02d559f9e0905abb (complete binding fixture security baseline); 933b91921df7af93737f6d3b1b264f1076b3b147 (image-aware integration postcondition and managed raw-value fixture); 7bbcec86d44419466d891020be9d66956193d5cc (matrix setup migrated to image overloads).
- These are test-fixture and assertion-contract corrections backed by the intended production behavior. No production Recovery code, stage transitions, Journal identity, ACL policy, or failure assertions were relaxed. No Baseline fields have been removed.
- Next: wait for the full Actions run on the latest commit. If it passes, add an explicit assertion that VendorBinary is absent after reconstruction, plus a guard test that a live replacement key is never overwritten; then move the original root Class into an explicit Baseline capture/serialized field. Do not remove the full-tree fields before the compact codec and restart/corruption compatibility tests are complete.
### Follow-up: #1008–#1011 precise integration-matrix diagnosis

- #1008/#1009 retained one failed assertion in the old exact-tree postcondition. #1010 isolated the next failure to Recovery matrix scenario 3 (Attach, TemporaryKeyValidated): the test fixture prepared a populated temporary key with the new image contract, but its injected publish-failure/retry setup was inconsistent with the adapter's state.
- Inspection found the remaining stale setup at the TemporaryKeyPublished boundary: it reopened and populated via the legacy full-tree overload even though the same matrix now verifies the minimal image. This caused the test to compare/populate different expected inventories. Corrected that final setup call to use restore_image for both OpenValidatedBaselineTemporaryKey and PopulateAndValidate.
- #1011 (commit f600444e...) was running while this correction was made; its result is not accepted as validation for the later correction. New commit 582a8e4679f48f17f3b6c26e9ed9bff519c2060c applies the consistent image contract at all matrix setup stages.
- No production code changed in this follow-up. The original root Class is still sourced from registry_tree, and no Baseline inventory fields have been removed. Await the workflow for commit 582a8e4 before continuing.
## PBR-02 — #1012 and #1013 failure review (2027-01-01)

- #1012: portable-core failed in micbridge_endpoint_operation_journal_tests; windows-apo-release passed. #1013: windows-apo-release failed in the same test; portable-core passed. Both are genuine CTest failures, not compile/link failures.
- The recovery matrix diagnostic in #1012 reached scenario 7 (Detach, originally TemporaryKeyCreated), but the pending record had advanced to BaselineKeyRestored before the final failure. #1013 reached scenario 10 (Detach, already BaselineKeyRestored) and failed at the same terminal boundary. Both report BindingResult::BaselineFailure (numeric 3), retain the pending record and retain the published key/ownership marker.
- This narrows the common failure to the final Journal-completion path (or a precondition immediately before it), not image construction/population/publishing. The executor's terminal action validates the published image, then calls typed Journal Complete with the persisted endpoint, OperationId, Kind and BaselineKeyRestored stage, then removes the marker. Since the record remains pending, completion did not successfully retire it.
- The independent typed Journal tests also show failures around completing a persisted typed identity, while the concurrent-stage test's completion fails. The exact internal false-return point inside FileEndpointOperationJournal::Complete (mutex acquisition, typed record validation, or atomic retirement) has not yet been proven from the CTest console output. Do not change Complete's identity/stage contract or relax tests based on speculation.
- No production or test code was changed in response to #1012/#1013. The preceding test changes remain unvalidated. Next action: instrument the typed Complete path with precise, non-secret diagnostics and add isolated tests for stage-5 completion/retirement, including checking the pending filename and completed tombstone; then fix only the proven cause. Preserve the rule that Journal completion precedes marker cleanup and that failed completion retains both the record and marker.
- Baseline reduction remains paused at PBR-02. No serialized Baseline fields have been deleted, and no Windows hardware test is authorized until PBR-07 and all Actions pass.

## PBR-02 — #1014 terminal Journal/ACL retry follow-up (2027-01-01)

- #1014 run ID: 53192425870, head commit: ef296be53b6465c8d2753295d12343b9621cc4f4.
- First attempt: portable-core passed; windows-apo-release failed 1 of 16 CTest tests. The only failing target was micbridge_endpoint_operation_journal_tests. The exact assertions were:
  - "recovery safely reapplies an already-applied ACL descriptor"
  - "journal clears only after the retried ACL postcondition succeeds"
- This is not evidence of a compile/link issue. It also does not prove the production Recovery Executor's terminal stage-5 completion is the failing path: these two assertions belong to the test-only SimulateAclRecovery helper, which drives FaultInjectedAclStore and then calls FileEndpointOperationJournal::Complete directly. The helper begins a typed Detach journal record at IntentPersisted and attempts completion using that persisted stage after its simulated ACL retry. That setup must be checked against the approved completion contract before changing production code.
- Re-read FileEndpointOperationJournal::Complete, JournalUpdateLock, RetireJournalHandle, and UpdateStage. Typed Complete currently acquires the per-endpoint mutex, opens the pending record, validates EndpointId + OperationId + Kind + Stage, then atomically renames the exact validated file to an OperationId-specific .completed tombstone with ReplaceIfExists=FALSE. It does not currently enforce BaselineKeyRestored as the only completable stage; this is a contract discrepancy to investigate, not permission to weaken identity checks.
- The CTest console output contains no Complete diagnostic reason, so the exact false-return point remains unproven. A rerun of only the failed Windows job was started for run 53192425870 (rerun job ID 164722497220); its result is pending at this log update.
- Do not alter Journal locking, identity validation, rename/disposition, or test expectations until the rerun and a focused reproduction establish the failure point. Next: obtain rerun result; then make the ACL retry fixture model a valid completed Recovery state (including durable stage progression to BaselineKeyRestored if required by the contract), and add a direct test proving Complete rejects premature completion while still succeeding after the final verified stage. Preserve pending Journal and marker on every failure.
- PBR-02 remains paused. No Baseline fields have been deleted and no Recovery stages or external-data protections have been relaxed.

---

## 2027-01-01 — Simplification decision and direct Baseline consumer audit

This addendum supersedes any earlier wording in PBR-02/PBR-03 that implies Recovery must be redesigned merely to reduce the Baseline. The objective is data minimization, not a new Recovery architecture.

### Binding operating rule (user-approved)

1. **Do not redesign Recovery to reduce Baseline.** Preserve its planner, executor, restorer, durable stages, operation identity, temporary-key lease/publication protocol, marker lifecycle, and fail-closed behavior.
2. Audit every production read and write of each Baseline field before classifying it.
3. Remove only fields proven to have no production consumer, or remove a duplicate representation after its remaining consumer has been redirected to the authoritative representation.
4. Keep storage/schema/serialization changes separate from Recovery behavior changes. A storage cleanup must preserve the same observable recovery and restore behavior.
5. Make one small field/group change at a time. Do not remove tests or weaken assertions to make a schema change pass.
6. Keep the current format readable until the replacement format and all production consumers are ready; do not silently reinterpret existing bytes. Any clean-start format switch remains explicit and atomic.
7. If the audit shows a field is still required by a production path, retain it for now and document the exact consumer rather than forcing its removal.

### Direct source audit — findings

The following production files were fetched from this branch and inspected for field accesses:

- `clean/src/device/endpoint_binding_manager.h` — SHA `60ba24fd9e8a3e77a783122f058c0c8f554a9beb`
- `clean/src/device/endpoint_binding_manager.cpp` — SHA `54dcf3cf8ee44c29e2d78779309dbfbe76e33ae0`
- `clean/src/device/endpoint_baseline_restorer.cpp` — SHA `14fb343708173f7d131f57c1cf53705ab53cb2d5`
- `clean/src/platform/windows/endpoint_baseline_store.cpp` — SHA `438b3c3c0ff97a50fd8a59f4552821b3bd1277d8`
- `clean/src/platform/windows/windows_endpoint_registry.cpp` — SHA `3df276a50c9c0fc8b7021b8de4515411a7d55bd1`
- `clean/src/device/endpoint_recovery_executor.cpp` — SHA `cddcf83623d9a49bc1a01ebd9181b72fa2d9ae4a`

| Baseline field | Production consumer evidence | Audit classification |
|---|---|---|
| `fx_key_existed` | Capture validation, Restorer branch selection, Windows Registry restore/recreate checks, and Restore Image construction | REQUIRED |
| `device_key_security` | Restorer validation and restore; Windows adapter applies/restores parent security | REQUIRED |
| `fx_key_security` | Restorer validation and restore; Windows temporary-key lease applies and verifies the child security descriptor | REQUIRED |
| `association` | Attach writes/readback; Restorer conflict-checks and restores the original Association; temporary Restore Image includes it | REQUIRED |
| `composite_fx` | Attach derives/writes it; Restorer performs conflict-aware CLSID restoration; temporary Restore Image includes it | REQUIRED |
| `endpoint_effect` | Read as a fallback seed when CompositeFX is absent; no write/delete found in the audited Attach/Detach path | READ-ONLY SEED; retain only while the missing-key reconstruction path consumes it; never restore it as a managed value |
| `fx_values` / `fx_values_captured` | Captured from the recursive tree root, serialized separately, and consumed by Windows `PrepareAttachSecurity` to recreate an originally existing key and verify its root values | LIVE CONSUMER, BUT DUPLICATED DATA; not safe to delete until that consumer reads the authoritative root-value representation instead |
| `registry_tree` | Used by Windows temporary-key lease population/validation and several Registry adapter recovery/reconstruction paths; the root node also currently supplies Class | LIVE CONSUMER; cannot be removed as an unused field |
| Restore Image `fx_key_class` | Temporary-key lease validates the temporary key Class; currently extracted from the root node of `registry_tree` | REQUIRED RECOVERY METADATA; split from the recursive tree as a narrowly scoped field before considering removal of tree data |
| Restore Image `endpoint_effect_seed` | Carries the read-only fallback seed into the temporary-key reconstruction image | CONDITIONAL READ-ONLY SEED; must not be treated as a managed value or written over an external value |

### Concrete simplification opportunities (no Recovery redesign)

- `fx_values` is not unused. It duplicates the root node's values in `registry_tree`. The safe simplification is to choose one authoritative root-value representation and redirect the `PrepareAttachSecurity` reader before removing the duplicate serialized copy.
- Root Class is currently embedded in the tree but Recovery only needs this narrowly scoped identity metadata for the temporary key. Make it an explicit captured Baseline field (or an equivalent explicit Restore Image source) and stop requiring a full recursive tree solely to obtain root Class.
- The recursive tree itself still has production consumers in the Windows temporary-key lease and Registry adapter. It must not be deleted until those exact consumers are proven to need less data and are redirected without changing their Recovery contract.
- `endpoint_effect` is not a managed restore value. Preserve its read-only seed semantics only where the exceptional missing-key reconstruction path requires it.
- The two ACL snapshots, original key-existence bit, Association, and CompositeFX all have active production consumers and are not candidates for deletion in this pass.

### Journal #1014 rerun result

Workflow run `53192425870`, attempt 2, commit `ef296be53b6465c8d2753295d12343b9621cc4f4`:

- `portable-core`, job `164722499050`: SUCCESS.
- `windows-apo-release`, job `164722497220`: SUCCESS.
- The two ACL retry/completion assertions that failed in the prior attempt passed on rerun. No production Journal or Recovery change is justified by that transient failure at this point. Keep the assertions intact and investigate only if reproducible.

### Revised execution sequence

The next work is deliberately narrower than the original PBR-03 proposal:

1. **PBR-02A — explicit root Class capture:** introduce an explicit field for the root Class currently read from the recursive tree; preserve all current consumers and round-trip validation.
2. **PBR-02B — remove the duplicate root values representation:** redirect the exact `PrepareAttachSecurity` consumer to the chosen authoritative root-values source; then remove `fx_values`/`fx_values_captured` only after tests prove identical values, native types, and raw bytes.
3. **PBR-02C — reduce recursive tree contents only where a consumer audit proves they are unnecessary:** keep the temporary-key lease and recovery stages intact; do not remove nested data that a current production consumer still reads until that consumer is safely narrowed.
4. **PBR-02D — serialization cleanup:** update the format and validation only after the in-memory consumers are settled; retain explicit format/version checks and fail-closed parsing.
5. Re-run focused Baseline/Registry/Recovery tests after each small change, then the full Actions matrix. Do not begin the practical Windows test until the documented PBR closure gate is green.

### Current status after this audit

- Direct field-consumer audit: COMPLETE for the six production files listed above.
- Recovery redesign: NOT REQUIRED for the data-minimization objective; no Recovery production code changed by this audit.
- Production changes in this audit: NONE.
- Next implementation item: PBR-02A, after reviewing all construction, serialization, and test call sites for the explicit root Class field.

## PBR-02A failure review — Actions #1017–#1025

The nine runs #1017–#1025 failed while introducing and propagating the explicit `fx_key_class` field. These failures are implementation/fixture defects in PBR-02A; they are not evidence that the Recovery architecture needs redesign.

### Observed failure classes

- #1017–#1023: `endpoint_binding_tests` and/or `endpoint_operation_journal_tests` repeatedly failed the assertion `derive minimal immutable restore image for Recovery matrix`. The Restore Image now requires an explicit non-empty root Class, but some test baselines still populated only the old tree-root `class_name` field.
- #1024: Windows compilation failed with MSVC C2065 because a test-only `baseline.fx_key_class` assignment was inserted in `CaptureFxRegistryTree`, where no `baseline` variable exists.
- #1025: the Windows and portable test suites still failed Recovery integration assertions. Inspection traced the cascade to the crash-recovery test Registry fixture returning a root node without a Class. `ReadBaseline` correctly rejects an existing FxProperties root with an empty Class; Attach consequently fails before creating the expected baseline or Journal record, and the later recovery/retry assertions fail as a consequence.

### Corrections applied after #1025

- `clean/tests/endpoint_operation_journal_tests.cpp`: removed the misplaced assignment from the Registry capture adapter and added a real root Class to `CrashRegistry::CaptureFxRegistryTree`.
- `clean/tests/endpoint_binding_tests.cpp`: added explicit root Class to the remaining valid existing-key Restore Image/temporary-key fixtures, including the ACL target fixture and missing-key recreation fixture. Intentionally incomplete legacy/invalid-baseline fixtures remain incomplete so their fail-closed assertions retain meaning.
- Existing integration helper `MakeRecoveryIntegrationBaseline` already assigns the explicit Class to its root node and Baseline field; no weakening or replacement of its assertions was made.
- No production Recovery state transitions, Journal behavior, temporary-key lease contract, Registry ownership checks, or restore semantics were changed to address these failures.

### Format and compatibility decision

- The new format identifier remains `MBEPB007`; it serializes the explicit root Class and validates it against the unique empty-relative-path root node.
- Per the original clean-start requirement, do not add MBEPB001–006 compatibility absent a concrete deployment requirement. The earlier suggestion to preserve MBEPB006 reading is withdrawn; it is not part of the agreed scope.
- This is a schema/capture correction only. It does not authorize removing `registry_tree`, `fx_values`, or any Recovery primitive in this step.

### Current status and gate

- PBR-02A implementation: IN PROGRESS; fixture corrections are committed but not yet validated by a successful Actions run.
- PBR-02B and later items: BLOCKED until both required Actions jobs pass on the corrected commit.
- Windows installation testing: NOT AUTHORIZED; do not proceed before PBR-07 closes successfully.
- Next action: run the full `clean-architecture-build` workflow on the corrected branch head; inspect both `portable-core` and `windows-apo-release` logs. If either fails, diagnose the exact first failing assertion/compile diagnostic before making another narrowly scoped change.
## PBR-02A — Actions #1028 failure diagnosis

- Run #1028 (`53210148756`) was not a full success: `windows-apo-release` passed, while `portable-core` failed one test in `micbridge_endpoint_operation_journal_tests`.
- Exact failing case: `TestDetachRollbackAndRetryAfterSecondRegistryWrite`; first assertion `attach endpoint before detach rollback scenario`.
- Diagnostic emitted by the test: `initial attach result=3`, `pending_read=1`, `pending_count=1`, `baseline_count=1`, `composite_count=2`. `BindingResult` value 3 is `BaselineFailure`. This confirms that Baseline capture and durable intent creation had occurred; it does not yet identify which post-write completion/verification step returned the failure.
- All other 14 portable-core tests passed, including `endpoint_binding_tests` and `endpoint_baseline_store_tests`. Windows job passed all its registered tests and packaging steps.
- The failing portable-core job alone was re-run (attempt 2, job `164803755077`); at the time of this log update it remained in progress. The Windows job was not re-run.
- No source or test changes were made in response to #1028. Do not infer a root cause from the numeric result alone. Next step is to inspect the rerun result and, if reproducible, add narrow diagnostics around Attach's post-write security restore and typed Journal Complete path, then fix the actual failing contract without relaxing the assertion.
- PBR-02A remains IN PROGRESS. PBR-02B remains blocked; Windows installation testing remains prohibited until PBR-07 closes.
## PBR-02A — Actions #1029 Journal retirement collision

- Run #1029 (`53219001511`) completed with `portable-core` SUCCESS and `windows-apo-release` FAILURE. The Windows suite passed 15/16 tests; only `micbridge_endpoint_operation_journal_tests` failed.
- The Journal test reported `JOURNAL_TYPED_COMPLETE_DIAGNOSTIC win32=183 stage=5 kind=2` in `TestBaselineFinalizeOrderSurvivesRestartBeforeOrphanMarkerCleanup`. The typed Complete operation had already validated endpoint, OperationId, kind and stage; failure occurred in `RetireJournalHandle` while renaming the held Journal file to a predictable `<journal>.<OperationId>.completed` tombstone. Win32 183 is `ERROR_ALREADY_EXISTS`.
- Other assertions in the same test then failed because the pending Journal was not retired. Separate failures in the same test executable include typed completion at IntentPersisted (which is a test-contract defect: it should advance through the durable stages to BaselineKeyRestored before Complete), and Attach returning `BaselineFailure` in the detach-retry fixture. These are recorded separately and must not be masked by the rename fix.
- Production change: `RetireJournalHandle` now creates a fresh GUID retirement filename per attempt, keeps `ReplaceIfExists=FALSE`, retries only a genuine destination-name collision, and logs other rename errors. It does not overwrite/delete an existing destination, does not alter the pending Journal before a successful handle-based rename, and preserves exact identity/kind/stage validation at the caller.
- Commit: `fc7a20192f5f9044c1b52cd6fa6623b28cbed4f7`.
- PBR-02A remains IN PROGRESS. This fix is not validated until a full Actions run passes both `portable-core` and `windows-apo-release`. Do not proceed to PBR-02B or Windows installation testing.
## PBR-02A — Actions #1030 follow-up after retirement-name change

- Run #1030 (`53219673949`, commit `fc7a20192f5f9044c1b52cd6fa6623b28cbed4f7`) failed in both `portable-core` and `windows-apo-release`; each had one failing `micbridge_endpoint_operation_journal_tests` executable.
- The unique non-replacing tombstone-name change did not close the broader Recovery failures. Logs show production recovery matrix failures (`scenario=7` Windows and `scenario=7` portable) and the ACL retry postcondition tests still fail. The portable test also reported `win32=183` in a separate direct typed-completion test. Therefore the previous change is insufficient; do not claim the rename collision is resolved.
- In the Windows matrix diagnostic, the persisted Journal record remained at `BaselineKeyRestored`, operation identity matched, marker and published baseline remained present, while the attempted scenario was reported at stage 2. This is evidence of a mismatch between the matrix's expected/actual stage or retry path, not enough to conclude a rename collision. Further inspect the production executor stage handling and test fixture before changing production code.
- #1031 (`53219918109`, commit `55b56118b716410d9fb949bec91ab06ea510767f`) is running on both jobs after the worklog update. Its result is the next gate.
- No additional production change is authorized by this log entry. Keep PBR-02A open; do not begin PBR-02B or Windows installation testing. The test that completes a typed Journal at `IntentPersisted` also remains to be corrected to drive the record to `BaselineKeyRestored` before completion, with a separate early-completion rejection assertion.
## PBR-02A — Actions #1031 and #1032 failure analysis

- #1031 (`53219918109`, head `55b56118b716410d9fb949bec91ab06ea510767f`) failed on both jobs. `portable-core` failed `TestDetachRollbackAndRetryAfterSecondRegistryWrite`: initial Attach returned `BindingResult::BaselineFailure` (3), leaving one typed pending intent and one Baseline. `windows-apo-release` failed `micbridge_endpoint_operation_journal_tests` in production Recovery matrix scenario 10 (Detach, `BaselineKeyRestored`) and the DACL-stage retry/postcondition tests.
- #1032 (`53220224251`, head `88f03331e1e4ac7bd1b33db528329a33e536ebff`) passed `portable-core` but failed `windows-apo-release`. The same Windows production Recovery matrix scenario 10 failed at Detach / `BaselineKeyRestored`; the Journal remained pending with matching OperationId and stage, and the published baseline plus ownership marker were still present. DACL-stage recovery repeatability and ACL retry postcondition assertions also failed. The portable Attach failure from #1031 did not reproduce in #1032.
- The #1032 failure is not a compile failure and not a general Baseline capture failure: Windows built successfully, `endpoint_binding_tests` passed, `endpoint_baseline_store_tests` passed, and 15/16 Windows CTest executables passed. The failure is concentrated in `endpoint_operation_journal_tests` and production Recovery finalization/retry behavior.
- The `RetireJournalHandle` random non-replacing tombstone change from commit `fc7a20192f5f9044c1b52cd6fa6623b28cbed4f7` has not yet been proven to resolve the original typed Complete collision. The direct typed-completion test passed in #1032, but the production recovery matrix still fails at finalization. Do not assume the same root cause without a diagnostic at the exact failing call.
- Current code review confirms `EndpointRecoveryExecutor::FinalizeJournalThenCleanupMarker` can return `BaselineFailure` only when the image build or typed `journal_->Complete(...)` fails; failures opening/populating/removing the validated lease return `RegistryFailure`. The matrix's reported failure value is `BaselineFailure`, and the journal remains at stage 5, so instrument/inspect the image-build and Complete boundary specifically. The marker and published key must remain untouched on any failure.
- Do not change the Attach completion contract solely because Attach completes its successful ordinary operation at `IntentPersisted`; this is distinct from Recovery finalization at `BaselineKeyRestored`. The old test that called Complete at IntentPersisted must be corrected/audited separately, but stage validation changes require a full production call-site audit.
- No production changes were made for #1031/#1032. PBR-02A remains IN PROGRESS; PBR-02B and Windows installation testing remain blocked. Next action: isolate the exact finalization return using narrow diagnostics and inspect the DACL retry path before another production change. Preserve all journal records and ownership markers on failure.
## PBR-02A — Actions #1033: finalization failure reproduced on both jobs

- Run #1033 (`53220718271`, head `5cad1bb98136f9f34d08e1e1fc645b15606896c2`) failed on both `portable-core` and `windows-apo-release`.
- `portable-core`: 14/15 test executables passed; `micbridge_endpoint_operation_journal_tests` failed Recovery matrix scenario 10 (Detach, initially `BaselineKeyRestored`, stage 5), with `failure=3` (`BindingResult::BaselineFailure`), one pending record, matching OperationId, marker present and published baseline present. The same test then reported multi-record inventory recovery failure.
- `windows-apo-release`: 15/16 test executables passed; the same test failed scenario 2 (Attach, initially `TemporaryKeyCreated`, stage 2), but the pending record had advanced to `BaselineKeyRestored` (stage 5), with matching OperationId, marker present and published baseline present. This again cascaded into the durable completion assertions.
- The two jobs therefore converge on the same terminal condition: the production executor reaches `BaselineKeyRestored` but returns `BaselineFailure` while finalizing the typed Journal. The registry publication and ownership marker are still intact; no destructive cleanup occurred.
- Source-path audit: `FinalizeJournalThenCleanupMarker` can return `BaselineFailure` for invalid plan/journal, Baseline load/image construction, or typed `journal_->Complete`. In the failing matrix, the plan is at stage 5 and the test's `BuildEndpointBaselineRestoreImage` precondition passed before recovery; the validated lease failure would instead return `RegistryFailure`. This narrows the remaining likely failure to typed `Complete`, but current CTest output does not expose the exact internal return point. Do not mark this as a proven rename failure yet.
- The direct typed-completion test and the restart-before-marker-cleanup test do not fail in #1033, so the problem is specific to the production recovery matrix/multi-record execution path rather than a universal inability to retire a Journal.
- No production code or test assertions were changed for #1033. The next change must be diagnostic-only and narrowly identify which typed Complete step fails during production recovery (lock, argument validation, path, open, record validation, or handle rename), including Win32 error and endpoint/OperationId. Preserve the pending record and marker on every diagnostic failure.
- PBR-02A remains IN PROGRESS. PBR-02B and Windows installation testing remain blocked. Do not make further speculative changes to tombstone naming or Recovery stages.

## PBR-02A — Actions #1033 diagnostic isolation update

- Re-fetched the current source before editing. endpoint_operation_journal.cpp was already instrumented at the typed Complete boundaries: Lock, Arguments, Path, Open, Validate, and Rename, including Win32 errors for failed OS operations.
- #1033 logs show both jobs fail in micbridge_endpoint_operation_journal_tests after Recovery reaches its terminal durable state. Portable scenario 10 (Detach, stage 5) reports BaselineFailure; Windows scenario 2 (Attach, starting at stage 2) also reports BaselineFailure after the durable record advances to stage 5. The pending record, matching OperationId, published key, and marker remain present.
- Neither job log contains any Complete.Typed diagnostic lines. The CTest output only exposes the outer Recovery result. Therefore the existing Journal diagnostics are not sufficient to prove that typed Complete was entered, nor to distinguish a logger initialization/output issue from an earlier return in the executor.
- Added narrow, stage-by-stage diagnostics in EndpointRecoveryExecutor::FinalizeJournalThenCleanupMarker around: preconditions, Baseline load, Restore Image construction, validated lease open, published-image validation, typed Journal Complete entry/result, and marker cleanup. Each record includes endpoint, OperationId, kind, and durable stage. No state transitions, completion conditions, registry operations, or failure return values were changed.
- Source commit: 559b95f306710d5b05bd32b0dd1a1893f8240be6; file clean/src/device/endpoint_recovery_executor.cpp, previous SHA cddcf83623d9a49bc1a01ebd9181b72fa2d9ae4a, new SHA 7f835ec0604dd9b9b79f2203b47c2a6dc60bcab1.
- This diagnostic-only commit is the next Actions validation point. Inspect both jobs and specifically search for Recovery Finalize and Journal Complete.Typed records. If the new executor diagnostics are absent, investigate test diagnostic-log initialization/output before making further changes.
- Do not alter RetireJournalHandle, typed Complete stage acceptance, marker cleanup ordering, Recovery transitions, or Baseline contents until the diagnostic boundary identifies the actual failing step.
- PBR-02A remains IN PROGRESS. PBR-02B and Windows installation testing remain blocked.

## PBR-02A — Actions #1035: diagnostic instrumentation validation

- Diagnostic source commit 559b95f306710d5b05bd32b0dd1a1893f8240be6 triggered workflow #1035 (`53221856138`). Both `portable-core` (`164814146563`) and `windows-apo-release` (`164814146979`) built successfully but failed CTest in `micbridge_endpoint_operation_journal_tests`.
- Portable Recovery matrix: scenario 9, Detach, entered at `TemporaryKeyPublished` (stage 4), returned `BaselineFailure` while the durable record had advanced to `BaselineKeyRestored` (stage 5); matching operation identity, published key, marker and pending Journal remained. The ACL retry/postcondition assertions also failed.
- Windows Recovery matrix: scenario 2, Attach, entered at `TemporaryKeyCreated` (stage 2), returned `BaselineFailure` while the record had advanced to stage 5; identity, published key, marker and pending Journal remained. Detach retry and ACL retry/postcondition assertions also failed.
- The Actions CTest output contains no `Recovery / Finalize.*` or `Journal / Complete.Typed.*` lines. The new records are written through the ProgramData backend logger, not stdout; therefore their absence from CTest output does not establish that the code path was not entered. The current diagnostic transport is not observable in the CI test output and cannot yet isolate the failing boundary.
- No Recovery state, Journal completion rule, marker cleanup order, Baseline field, or test assertion was changed. The diagnostic-only commit is not a passing validation point.
- Next step: inspect the test harness and logger initialization/visibility. Add a test-observable diagnostic sink or narrowly scoped test trace that reports the exact finalization boundary to CTest without changing production outcomes or weakening assertions. Preserve the pending Journal and marker on all failure paths. Do not add speculative fixes to Complete or the registry lease.
- PBR-02A remains IN PROGRESS; PBR-02B and Windows installation testing remain blocked.

## PBR-02A — test-visible finalization trace

- Follow-up inspection confirmed the finalization diagnostics used the ProgramData Backend logger, while the CTest failure output did not expose that log file. The absence of those records in Actions output was therefore not evidence about which branch executed.
- Added a narrowly scoped mirror for the existing finalization trace to stderr only when MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS is defined. Production builds without the test hook retain the normal Backend logger and do not emit this test trace. The trace covers the already-instrumented finalization boundaries; no Recovery behavior, return values, Journal protocol, marker ordering, or assertions changed.
- Commit: 4f6076e0ad63c30ca514a032d5d0277188f1d9ee; file clean/src/device/endpoint_recovery_executor.cpp; prior SHA 7f835ec0604dd9b9b79f2203b47c2a6dc60bcab1; new SHA 3e09105cd13da5cdc021e0bae007dec33f0ec6bd.
- No Actions run was returned for this commit when queried by push or pull_request event. Do not infer build status. Verify the branch head and workflow trigger before claiming validation; once the workflow is available, inspect both jobs and use the new RecoveryTrace output to identify the exact failing boundary.
- PBR-02A remains IN PROGRESS; PBR-02B and Windows installation testing remain blocked.

## PBR-02A — Actions #1035–#1039: test-process crashes and trace correction

- User reported #1035–#1039 failed. Confirmed run #1035 (53221856138), #1038 (53225047228), and #1039 (53225327651) as failed. #1038 and #1039 both fail in BOTH portable-core and windows-apo-release.
- Unlike the earlier assertion-only failures, #1038/#1039 CTest report process-level `SEGFAULT` in both `micbridge_endpoint_binding_tests` and `micbridge_endpoint_operation_journal_tests`. Other test executables, including Baseline Store, Registry ownership transaction, Registry Security Override, and Windows Endpoint Registry tests, pass. This is not evidence of a typed Journal rename failure: the process crashes before CTest can print the in-test failure assertions or RecoveryTrace output.
- The trace mirror introduced in commit 4f6076e used `std::fwprintf(stderr, ...)`. Since the test process already writes narrow output to stderr/stdout, mixing wide and byte-oriented operations on the same C stream can cause undefined behavior once stream orientation is established. This is a concrete instrumentation defect candidate consistent with the new process crashes. It is not yet proven as the sole cause.
- Corrected the trace mirror to use byte-oriented `std::fprintf` in commit 0fd09c5d6e7e1c0af3b657bf9d0113b41d5a2205 (file clean/src/device/endpoint_recovery_executor.cpp; previous blob SHA 3e09105cd13da5cdc021e0bae007dec33f0ec6bd; new blob SHA f45f2b95de0d27a5c532ae53d17fcdd2e94bcb04). Trace remains gated by MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS; production behavior and Recovery state transitions are unchanged.
- No Actions run was returned for commit 0fd09c5 when queried by push event. This correction is UNVALIDATED. Do not claim the segfaults are fixed until the next clean-architecture-build run completes both jobs and both affected test executables pass.
- Do not change Journal completion, registry lease, DACL recovery, or Baseline schema while the test-process crash is unresolved. If crashes persist, remove the stderr mirror and use an explicit test-owned trace sink instead of writing through the process standard stream.
- PBR-02A remains IN PROGRESS; PBR-02B and Windows installation testing remain blocked.


## PBR-02A — Actions #1041 / run 53226131434: root cause found and corrected

- Inspected both jobs for run 53226131434. Both compile successfully, then CTest crashes in `micbridge_endpoint_binding_tests` and `micbridge_endpoint_operation_journal_tests`; the other test executables pass. This reproduces the same two-test process crash in both Windows and portable jobs.
- The compiler emitted MSVC warning C4717 at `endpoint_recovery_executor.cpp:22`: `WriteRecoveryFinalizationTrace` is recursive on all control paths and will cause runtime stack overflow. Source inspection confirmed the helper called itself unconditionally instead of forwarding to `micbridge::diagnostics::WriteDiagnosticLog`. This is the direct cause of the observed crashes; the earlier wide/narrow stderr hypothesis was not the root cause.
- Corrected the helper to call the qualified Backend logger, retaining the test-hook-gated byte-oriented stderr mirror. No Recovery state transition, Journal rule, marker cleanup, Baseline field, or assertion was changed.
- Fix commit: `7a64a03a5cfe981e810f9a0b9f12e80bdd3a2416`; source blob SHA: `71a975d9c493a2f81f95b9303bdcf0730232d8e5`.
- Validation is pending. Do not proceed with PBR-02B or remove duplicate Baseline fields until both Actions jobs pass and both previously crashing test executables pass.
- PBR-02A remains IN PROGRESS; PBR-02B and Windows installation testing remain blocked.


## PBR-02A — Actions #1043 / run 53227359819: recursive logger fixed; remaining Journal-stage contract failures

- Run #1043 was triggered by commit `bcf2c6ffd0b95b06250f263d60e49d8936459eab`. Both jobs completed compilation; warning C4717 is absent, and the previous process-level crashes are gone.
- `portable-core`: 14/15 test executables passed. `micbridge_endpoint_binding_tests` passed. `micbridge_endpoint_operation_journal_tests` failed these assertions: detach retry after transient Association failure; successful detach retry clears Journal; retry reapplies complete baseline descriptor; Journal clears only after simulated ACL postcondition succeeds.
- `windows-apo-release`: 15/16 test executables passed. `micbridge_endpoint_binding_tests` passed. `micbridge_endpoint_operation_journal_tests` failed: concurrent-stage fixture could not complete using its persisted identity.
- The new RecoveryTrace proves that the production finalization path in the integration matrix reaches all of: Preconditions, BaselineLoad, BuildRestoreImage, OpenValidatedLease, ValidatePublishedImage, typed Journal Complete, and MarkerCleanup successfully. The recursive trace helper fix is therefore validated as a crash fix, but the workflow remains failed.
- Initial source audit shows a likely test/contract mismatch that must be resolved deliberately: the ACL simulation and concurrent-stage fixtures call typed Journal Complete while their durable stage is earlier than `BaselineKeyRestored`; the production Restorer also passes its original intent stage when completing an ordinary Detach. The typed completion gate must not be weakened casually, because the temporary-key state machine requires completion only after the baseline key is restored and verified. Conversely, ordinary restore-at-IntentPersisted has no temporary-key stages and needs an explicit, safe completion contract.
- Next action: audit every typed Complete call site and the Journal's stage-validation implementation. Define and test the valid completion stages by Recovery path (ordinary RestoreBaseline versus temporary-key publication) while preserving fail-closed behavior, then update only fixtures whose modeled stage is genuinely incomplete. Separately trace the portable Detach retry's actual return point; do not assume it is only the Journal stage check.
- No source changes were made after run #1043. PBR-02A remains IN PROGRESS; PBR-02B and Windows installation testing remain blocked.


## PBR-02A — Actions #1044 / run 53227852936: failure narrowed to typed Journal retirement

- Run #1044 ran commit `e371a77e235490cafaae64c79f58118bb22f8500`; both jobs compiled. The previous logger recursion/SEGFAULT is absent. Only `micbridge_endpoint_operation_journal_tests` failed in each job; all other test executables passed (Windows 15/16, portable 14/15).
- Windows: the exact typed-completion fixture reports `GetLastError()=183` (`ERROR_ALREADY_EXISTS`) when completing a persisted Detach at `BaselineKeyRestored`. The follow-on assertion that restart sees no pending Journal record fails. The concurrent-stage completion fixture also fails. Source audit confirms typed `Complete(id, operation_id, kind, stage)` validates the exact persisted tuple and then calls `RetireJournalHandle`; that helper tries up to four unique `.completed` tombstone names using `SetFileInformationByHandle(FileRenameInfo)`, treating 183 as a name collision.
- Portable: production Recovery matrix scenario 2 (Attach, initial stage `TemporaryKeyCreated`) restores/publishes the baseline, advances the durable Journal to stage 5, and retains the marker, but final typed Journal completion fails. The same job's simulated ACL retry tests consequently fail to clear their pending records. Other matrix scenarios reach JournalComplete and MarkerCleanup successfully.
- The evidence points to Journal retirement/completion rather than Baseline RestoreImage or the Recovery executor: preconditions, Baseline load, restore image construction, validated lease, and published-image verification all pass before the failing typed completion. However, the current test output does not expose the exact failed branch inside typed Complete/Retire, and 183 alone is not sufficient to justify changing rename semantics.
- Next action is a narrowly scoped diagnostic-only change inside typed Journal Complete/Retire, gated by `MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS`, to emit the branch, attempt number, generated tombstone path, and Win32 error to the test stderr. Inspect current SHA before editing. Do not weaken identity/kind/stage validation, do not replace/delete a destination, and do not alter Recovery stages. After the diagnostic run, fix the exact retirement defect and retain collision-safe fail-closed behavior.
- No source changes were made for #1044. PBR-02A remains IN PROGRESS; PBR-02B and Windows installation testing remain blocked.


## PBR-02A — Journal retirement diagnostic instrumentation

- Added a narrowly scoped trace to `clean/src/platform/windows/endpoint_operation_journal.cpp`, compiled only when `MICBRIDGE_ENABLE_REGISTRY_TEST_HOOKS` is defined.
- The trace emits the retirement branch (`collision`, `rename_failure`, `rename_success`, or `collision_limit`), attempt number, operation ID, exact generated tombstone path, and Win32 error to CTest stderr.
- No Journal behavior changed: typed identity/kind/stage validation is unchanged; rename remains non-replacing; no existing destination is deleted or overwritten; the pending Journal record is retained when retirement fails.
- Source commit: `a397d637d90bc8b46f5d4a4de4b9937141775161`; source blob SHA: `3959567f41b8d88c38ba1f92b30a5be77438860b`.
- Await the next Actions run to identify the exact failure branch before any behavior change. PBR-02A remains IN PROGRESS; PBR-02B and Windows installation testing remain blocked.
