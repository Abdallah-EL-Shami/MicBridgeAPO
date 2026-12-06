# Install Transaction Provenance — Design Proposal

Status: threat model approved for local non-administrator protection; implementation pending; no cleanup authorization.

This proposal defines the missing evidence lifecycle for a future MicBridge installation. It does not change installer behavior, legacy audit results, or uninstall authorization. Existing installations without evidence created at their original installation time remain manual-review cases.

## 1. Security objective and limits

The evidence must distinguish a MicBridge mutation performed by a known successful install transaction from a coincidentally matching path, CLSID, value, file hash, backup, or unsigned journal entry.

The design has two separate trust layers:

1. **Release provenance:** a detached CMS signature over the release manifest, verified against a product signer trust policy provisioned independently of the package. This identifies the approved release and the exact installer/module binaries.
2. **Machine transaction continuity:** a per-machine signing key created during the elevated installation and used to sign the transaction evidence after the install has completed and its post-state has been verified. This links the release to one concrete machine transaction; it is not a publisher signature.

A local CNG key is accepted for the approved threat model: protect transaction evidence against ordinary, non-elevated users and detect accidental or non-privileged tampering. The product explicitly does not attempt to resist a local Windows administrator, SYSTEM, offline disk modification, or a compromised operating system. A local administrator may change key permissions, invoke the key, replace evidence, or modify the operating system.

The implementation must therefore:

- Use a machine-scoped, non-exportable CNG signing key with a restrictive DACL and verify the effective key permissions.
- Prefer the Microsoft Platform Crypto Provider only when TPM availability and provisioning can be verified; otherwise use the Microsoft Software Key Storage Provider and report that protection class accurately. TPM is an optional local hardening measure, not an external trust dependency.
- Keep private key material on the machine; never embed, export, upload, or commit it.
- Make no network calls and require no remote service, cloud attestation, or external proof.
- Describe the guarantee only as non-administrator tamper resistance/tamper evidence. Never label it administrator-proof.
- Keep `OwnershipProven`, `ComOwnershipProven`, and `IsExecutionAuthorized` false until the complete local transaction evidence lifecycle is implemented and independently verified.

## 2. Transaction lifecycle

### 2.1 Before the first system mutation

The installer must:

1. Verify the release manifest signature, signer policy, release identity, and hashes of every installer component that can mutate system state.
2. Create a fresh non-empty `TransactionId`; bind it to the release-manifest transaction ID, product version, machine identity, selected endpoint device ID, and canonical install root.
3. Create or open a machine-scoped CNG signing key through a documented provider policy. Prefer the Microsoft Platform Crypto Provider when TPM availability and provisioning can be verified; otherwise classify the key as software-backed. Record provider, algorithm, key name, public-key SPKI hash, and key creation result. Never store or ship a private key.
4. Apply a restrictive key ACL and verify the effective DACL. Document that this is protection against non-privileged modification, not against local administrators.
5. Capture the exact pre-mutation state for every resource the transaction intends to change. For Registry this includes hive, canonical key path, value name, value kind, exact value bytes/data, key existence, and relevant security descriptor. For COM registration, capture the entire relevant key tree and security descriptors, not just the default server path.
6. Persist a transaction intent record before mutation. The record must identify every planned resource and the digest of its exact pre-state evidence. Failure to persist or sign the intent blocks all Registry/COM mutations.

### 2.2 During mutation

For each resource, append a journal event with:

- Schema version, sequence number, transaction ID, device ID, operation ID, resource identity, and operation name.
- Intent state before mutation and terminal state only after read-back verification.
- Exact pre-state and intended post-state digests, plus the evidence object references.
- UTC timestamp and failure code/reason where applicable.

The journal is an operational recovery log, not an ownership authority by itself. A journal digest in a receipt only detects a mismatch against that receipt; it does not establish who authored the journal.

### 2.3 Commit point after successful installation

Only after all install mutations and post-install checks succeed:

1. Read back every affected resource and capture the exact observed post-state.
2. Verify that each observed post-state matches the transaction's intended state. Any mismatch leaves the transaction incomplete and cleanup authorization unavailable.
3. Build a canonical, versioned transaction provenance payload. Canonicalization must be deterministic (UTF-8, fixed property ordering, invariant GUID format, normalized registry paths, explicit value kinds, and unambiguous binary encoding).
4. Bind the payload to the signed release manifest digest, release signer thumbprint, transaction ID, machine key public-key hash, endpoint device ID, install root, pre-state evidence digest, post-state evidence digest, and complete mutation-journal digest.
5. Sign the exact canonical payload bytes with the machine CNG private key. Store payload, detached signature, public key/certificate metadata, and evidence under the protected ProgramData transaction directory. Do not overwrite a prior transaction record.
6. Verify the newly written signature and all bindings from disk. Only then mark the install transaction committed and issue/update the machine-bound receipt to reference the provenance payload digest and signature digest.

A crash before this commit point leaves an incomplete transaction. Recovery may use the existing rollback/recovery machinery, but must not infer ownership or create a retroactive committed provenance record.

## 3. Verification before any future cleanup

A future verifier must be read-only and fail closed. It must independently:

1. Verify the release manifest CMS signature against a provisioned trust policy, including signer purpose, validity, revocation/timestamp policy, and key-rotation rules.
2. Verify the transaction signature using the public key bound to the recorded machine key identity. Confirm that the key provider and protection class meet the currently approved threat model.
3. Verify transaction, machine, endpoint, install-root, release-manifest, receipt, evidence, and journal digest bindings.
4. Verify that the transaction reached its committed state and that every mutation has a matching intent and verified terminal event.
5. Compare current Registry/COM/file state with the recorded post-state, without following reparse points or accepting ambiguous paths.
6. Preserve any resource whose current state differs from the signed post-state, whose baseline is missing, or whose ownership is shared/ambiguous.
7. Treat COM registration ownership separately from file ownership. A valid product DLL record does not prove exclusive ownership of a shared CLSID or AudioProcessingObject key.

No single matching hash, receipt, backup, journal, or signature may independently authorize deletion.

## 4. Resource-specific restoration policy

- **Previously absent key created solely by this transaction:** removal may be considered only if the complete current key tree and security descriptor still match the signed post-state, the transaction proves it created the key, and no shared/foreign values or subkeys have appeared.
- **Pre-existing key with values changed by MicBridge:** restore only the exact values changed by this transaction, and only when each current value still equals the transaction's recorded post-state. Preserve unrelated values and subkeys.
- **Pre-existing ACL:** restore only when the current ACL still equals the transaction's post-state and the saved pre-state ACL is valid. Any mismatch requires review.
- **Shared COM key or registration:** preserve by default. A file-level release signature or transaction signature does not establish exclusive COM ownership.
- **Files:** require exact signed relative path, file hash, file identity, and final handle validation. Unknown files and ambiguous backups remain preserved.

The operation must be idempotent and journal each restore intent and verified result. A partial restore must remain recoverable and must never be reported as complete.

## 5. Upgrades, rollback, and migration

- Every upgrade is a new transaction with its own signed pre-state and post-state evidence. It must reference the prior committed transaction without rewriting it.
- A rollback is a separate transaction with explicit links to the transaction being reversed. It must record the state it actually restores and verify the result.
- Receipt selection must reject corrupt or contradictory records; it must not silently skip an unverifiable receipt.
- Certificate rotation requires an explicit overlapping trust policy and documented revocation behavior. A hard-coded thumbprint in mutable package data is not a sufficient trust anchor.
- Existing installs that predate this protocol cannot receive historical ownership proof by rescanning current files or Registry. They remain inventory/manual-review cases.

## 6. Required tests before integration

All tests must use temporary directories and isolated Registry hives/keys; no test may mutate the host APO registration.

1. Release signature invalid, untrusted signer, expired/revoked signer, wrong purpose, and altered manifest.
2. Machine key missing, replaced, wrong provider, wrong public-key hash, invalid signature, and denied key access.
3. Non-admin evidence tampering, journal truncation/reordering, duplicate sequence, mismatched transaction/device IDs, and receipt/evidence digest mismatch.
4. Crash injection before intent persistence, between intent and mutation, after mutation but before read-back, during signing, and before receipt commit.
5. Pre-existing key/value, newly created key, shared COM values, foreign subkeys, changed ACL, and externally modified post-state.
6. Upgrade and rollback chains, repeated recovery, interrupted recovery, and receipt selection with corrupt older/newer records.
7. Windows PowerShell 5.1 and PowerShell 7 compatibility for the implementation.
8. A negative test proving that a local administrator threat is not claimed to be mitigated by the local CNG key.

## 7. Explicit non-goals and current gate

This proposal does not yet implement key creation, transaction signing, Registry snapshots, verification, or cleanup. The approved scope is local-only: no external service, remote attestation, network dependency, or external proof. Release trust continues to use the existing independently pinned publisher identity and signed release manifest. This document update does not change installer behavior or connect any prototype cleanup module to the installer.

The following gates remain closed:

- `OwnershipProven = false`
- `ComOwnershipProven = false`
- `IsExecutionAuthorized = false`
- No automatic APO removal
- No retroactive ownership inference for existing installations

The product owner has approved the Section 1 threat model: ordinary non-administrator protection only; local administrators are outside the security boundary; no external proof. Implementation may now proceed in isolated stages: (1) local CNG key lifecycle and ACL verification, (2) canonical transaction payload signing/verification, (3) binding to existing receipt and journal, and (4) read-only ownership assessment. The cleanup executor remains disconnected and all authorization flags remain false until those stages and their negative tests pass. A separate security review is required before any cleanup executor is connected.
