# Application / APO Provenance Separation Design

**Status:** design only; not implemented.
**Branch:** integration/rc2749-ui2757-install-repair.
**Predecessor:** APPLICATION-APO-OWNERSHIP-AUDIT.md.
**Non-goal:** this design does not authorize a bypass of the current APO receipt guard or a production install.

## 1. Problem statement

The current release pipeline emits one signed install-manifest.json for every file in the package. That inventory includes MicBridgeAPO.dll, application/UI files, installer scripts, and support modules. The current APO transaction receipt binds the shared release manifest and records hashes for installed files. Consequently, publishing an application file while retaining the old APO receipt can invalidate the old receipt's file/manifest binding.

The existing application transaction and application receipt do not solve this boundary: the transaction is file-oriented and the application receipt is currently bound to the same whole-package manifest. A second application installation also collides with the fixed application-install.receipt path.

## 2. Provenance domains

Introduce two independently signed component manifests, both signed by the pinned release publisher:

### Application component

- Stable component identity: MicBridgeAPO.Application.
- Owns desktop UI, device manager UI, application configuration/defaults, and application-only support files.
- Does not own MicBridgeAPO.dll, APO COM registration, endpoint Registry values, endpoint ACLs, or Audio service state.
- Has a dedicated application receipt whose manifest digest and installed-file inventory cover only this component.
- Receipt reports integrity only; it must not assert COM ownership or execution authorization.

### APO component

- Stable component identity: MicBridgeAPO.APO.
- Owns MicBridgeAPO.dll and only those APO runtime files that are part of the APO binary deployment.
- Its transaction receipt remains linked to endpoint identity, pre-install baseline evidence, post-install state evidence, mutation journal, and the APO component manifest.
- COM/endpoint ownership and execution-authority flags remain false unless a separately reviewed, independently evidenced mechanism changes those semantics. This work does not change those flags.

### Package envelope

Keep a signed package-level envelope for installer bootstrap and complete-package integrity. The envelope identifies the two component manifest files and their signatures by SHA-256, and carries a shared release ID. The envelope may cover the installer/bootstrap files, but a change to application-only files must not change the APO component manifest digest or the APO component receipt's installed-file list.

Do not reuse the legacy whole-package manifest as if it were a component manifest. Legacy schema 1/7 records retain their original meaning and validation path.

## 3. Manifest and receipt identity

The new component manifest schema must include, at minimum:

- schema version and fixed product identity;
- fixed component ID (Application or APO);
- product version and component version;
- release ID shared by the envelope;
- unique component transaction ID;
- exact relative file paths and SHA-256 digests;
- no unmodeled COM/Registry ownership claims.

The new APO receipt schema must bind to the APO component manifest digest and APO component transaction ID, not the package envelope digest. It must retain the existing endpoint GUID, baseline evidence, composite EFX baseline, post-install evidence, mutation journal digest, pinned signer, and detached machine-local signature requirements.

The application receipt must become transaction-specific (for example, application-install-<transaction-guid>.receipt) and maintain an explicit active pointer/selection rule. Never overwrite the only active receipt in place. The new receipt is written and independently verified before the active selection changes; previous receipts remain as history. Selection must be deterministic and reject multiple ambiguous active records.

## 4. Upgrade modes

| Mode | Permitted behavior |
|---|---|
| First install | Install both domains under one coordinator; commit both receipts only after both components and postconditions verify. |
| Application-only update | Allowed only when the installed APO component receipt validates independently and the APO component manifest/DLL are unchanged. |
| APO-only update | Allowed only when application component files remain unchanged and their active application receipt validates. |
| Coordinated update | Required when both component manifests change; one coordinator owns both transactions and their rollback. |
| Legacy receipt present | Use the compatibility procedure below. Never skip or rewrite the old receipt to force an application-only update. |
| Ambiguous/corrupt evidence | Stop before mutation and preserve all evidence. |

## 5. Legacy receipt compatibility and migration

The ten receipts reported on the user's device are historical evidence, not a migration list. Their last reported schemas were eight Schema 2 and two Schema 3, and their endpoint IDs were empty. This is not a current device read and does not identify which receipt, if any, is active.

For each legacy receipt, the compatibility reader must:
1. validate receipt integrity and machine binding;
2. validate the detached signature where required by that schema;
3. validate the exact signed legacy package manifest, signer, product version, release transaction ID, and all file hashes;
4. validate the receipt's transaction identity against rollback journals and completed rollback evidence;
5. classify it as active, completed-rollback history, invalid, or ambiguous;
6. preserve every original receipt and its source bytes.

A legacy receipt that binds the whole package cannot authorize an application-only update. A legacy installation may transition only through a coordinated migration after the active legacy state is fully validated. If the legacy receipt's file hashes no longer match, or endpoint identity is absent/ambiguous where required, stop and request a separately reviewed recovery plan. Do not synthesize a new component receipt from a receipt that failed validation.

## 6. Coordinated transaction protocol

The coordinator must use one durable parent transaction under the protected Recovery/transaction area and component child transactions. Its phases are:

1. **Read-only preflight:** validate package envelope, both component manifests, signatures, file leases, active component receipts, legacy receipts, endpoint identity, locks, and all pending recovery journals.
2. **Snapshot:** capture the exact current application files, APO DLL, relevant endpoint Registry values/ACLs, COM registration, and service state required by the existing rollback executors. Bind each snapshot to the parent transaction ID.
3. **Stage:** stage both component payloads and verify hashes before any publication or Registry mutation.
4. **Publish application:** publish application-owned files using the existing file transaction, but do not commit its active receipt yet.
5. **Publish APO:** publish the APO DLL and perform the existing endpoint/COM transaction using the established mutation journal and rollback executor.
6. **Verify:** independently verify both component manifests, installed hashes, APO runtime load evidence, endpoint/COM postconditions, and all child transaction journals.
7. **Commit receipts:** create and verify both component receipts; atomically update the active-receipt selection only after both receipts pass.
8. **Commit parent:** mark the parent transaction committed only after every required component and receipt postcondition is durable.
9. **Failure/recovery:** before parent commit, any failure invokes the parent coordinator to roll back all completed child actions in reverse dependency order. After interruption, startup must resume or roll back only after strict read-only preflight. Multiple or ambiguous pending parent transactions remain blocked.

A component receipt alone never marks the parent transaction committed. A partially published state is never reported as a successful upgrade.

## 7. Locking and recovery layout

- Reuse the existing protected operation lock and compatibility lock semantics; do not create a parallel lock namespace.
- New parent journals belong under the protected Recovery root.
- Child transaction records remain under their existing transaction directories and include the parent transaction ID.
- Continue reading legacy transaction directories and journals in place. Do not bulk-move or delete them.
- Every journal update must be durable and atomic, and recovery must verify path safety, ACLs, hashes, transaction IDs, component IDs, and parent/child linkage before any mutation.
- Keep .previous, corrupt, and forensic evidence when recovery cannot establish a single valid state.

## 8. Required test matrix

- Manifest separation: application-only file changes do not alter the APO component manifest; APO-only changes do not alter the application component manifest.
- Envelope binding: tampered/missing component manifest or signature is rejected.
- Receipt rotation: first install, second application update, second APO update, duplicate active receipt, interrupted active-pointer update, and fresh-process selection.
- Legacy: valid active legacy receipt, completed rollback history, ten historical receipts, empty endpoint ID, invalid signature, file tampering, unknown transaction, multiple active candidates, and ambiguous rollback state.
- Coordinator crash points: after snapshot, after application publish, during APO publish, after endpoint Registry write, after both component publishes, during receipt creation, between receipt creation and active selection, and before parent commit.
- Foreign modifications: application file edit, DLL edit, endpoint Registry/ACL edit, COM server path change, and reparse-point substitution.
- Recovery: fresh-process resume/rollback, repeated replay idempotence, multiple pending parent transactions, and preservation of unknown files/receipts.
- Compatibility: Windows PowerShell 5.1 and PowerShell 7; current installer/uninstaller, provenance, rollback, and package-staging suites.

## 9. Implementation gates

1. Add schema validators and fixture tests before changing package output.
2. Add component manifest generation and signature verification while retaining the legacy package envelope.
3. Add receipt history/active selection with migration tests.
4. Add parent coordinator and fault-injection tests.
5. Only then change installer behavior and package staging.
6. Require a clean signed build and artifact inspection before any user installation.
7. Perform the user's device preflight read-only immediately before the first real migration attempt.

**Current safety decision:** keep the APO receipt guard in place. No component split, legacy migration, receipt rewrite, or live endpoint operation is implemented by this design document.