# MicBridgeAPO Clean Architecture Rebuild

## Purpose

Create a clean Windows 10/11 desktop application by reusing only verified, necessary functionality from the legacy implementation. This branch is the new implementation workspace. The legacy source remains available for reference; it is not the architecture to extend.

## Non-negotiable behavior

1. Installing the application installs only the application into one normal application directory (default: `%ProgramFiles%\\MicBridgeAPO`). It does not install or attach the APO.
2. Application install/update does not depend on package folders, receipts, provenance handoffs, bootstrap gates, or legacy transaction journals.
3. APO attach/remove is an explicit device action initiated from the device-selection UI and is independent of application install/update.
4. Updating the application replaces application-owned files only. It must not detach/re-attach the APO, rewrite device bindings, or replace the original Windows baseline.
5. The original Windows state that the application itself must be able to restore is captured once, before the first application-managed system mutation. Updates never overwrite that baseline.
6. Final uninstall removes application-owned files and application-managed APO registration/bindings, then restores the saved original Windows state. Uninstall must not delete unrelated files or alter unrelated Windows audio/device state.
7. No application runtime files or logs are written to `C:\\ProgramData\\MicBridgeAPO`.
8. Logging must identify operation start, completed stages, failures, and actionable error details. Audio real-time processing callbacks must not perform blocking file I/O.
9. Keep the agreed dark navy UI and two tabs: device selection and status. A device may remain unselected.
10. Report APO as PROCESSING only when the APO instance is configured, `LockForProcess` succeeded, and fresh TX/RX activity confirms processing.

## Proposed source layout

- `src/apo/`: APO implementation, COM exports, format negotiation, processing path.
- `src/device/`: capture endpoint enumeration and explicit attach/remove operations.
- `src/app/`: application startup, lifecycle, configuration, and operation coordination.
- `src/ui/`: device-selection and status UI; preserve the agreed visual specification.
- `src/platform/windows/`: narrowly scoped Windows Registry, COM, endpoint, and baseline adapters.
- `src/diagnostics/`: structured application logging and APO-safe diagnostic handoff.
- `installer/`: straightforward install, update, and final-uninstall entry points.
- `tests/`: unit, static, packaging, and Windows integration checks.
- `.github/workflows/`: clean CI for build, PE inspection, package assembly, and available automated tests.

The exact language/framework split will be decided after mapping the existing implementation dependencies; do not create duplicate implementations merely to fill this layout.

## Legacy functionality to evaluate for reuse

- APO C++ processing and COM implementation.
- COM class/export definitions and required WDK build configuration.
- Capture endpoint discovery and stable endpoint identity handling.
- Existing UI styling/components that match the agreed design.
- Windows state capture/restore logic, only after validating precisely which values the application changes.
- Useful diagnostic messages and non-real-time telemetry.

## Explicitly excluded from the new architecture

Do not port the legacy receipt/provenance/bootstrap framework, package-folder runtime model, publisher-confirmation ceremony, application/APO receipt coordination, broad recovery journals, or legacy installer orchestration. Do not copy old install/uninstall scripts wholesale.

## Windows APO build and validation requirements

- Disable the embedded manifest for the APO DLL target where required by the supported APO deployment model.
- Rebuild the DLL in CI and inspect the produced PE file automatically.
- Complete the APO signing/deployment package requirements; signing a PowerShell script or release archive is not a substitute.
- Keep application update separate from APO deployment and device binding.
- A successful CI build is not proof of successful AudioDG loading. Actual Windows loading must later be verified with AudioDG protection enabled on a test machine.

## Implementation sequence

1. Map source files, responsibilities, dependencies, and reusable functions from the legacy branch.
2. Establish the minimal clean project skeleton and a buildable APO target.
3. Port and validate the APO core and COM exports.
4. Implement endpoint discovery and explicit attach/remove operations.
5. Implement the agreed UI and truthful runtime status.
6. Implement one-time baseline capture and deterministic restore, based only on the actual mutations the new code performs.
7. Implement plain application install/update/final uninstall, independent of APO receipts.
8. Add PE inspection, packaging, and CI checks.
9. Perform real Windows APO loading and device tests separately from CI.

## Safety boundaries during development

All work in this repository branch is source/build work only. No installer, uninstaller, Registry mutation, ACL change, or device attach/remove operation is to be run on the user's computer as part of code development. Never modify `main` from this workflow.
