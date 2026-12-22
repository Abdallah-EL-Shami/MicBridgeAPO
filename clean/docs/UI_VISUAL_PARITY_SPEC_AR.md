# MicBridgeAPO — UI Visual Parity & Windows Validation Specification
**Status:** Design/repair specification; implementation not yet complete  
**Date:** 2026-12-22  
**Target branch:** `fix/ui-parity-shortcut-20261222`  
**Related PR:** #11 — Fix no-selection status and add Desktop shortcut

## 1. Purpose and acceptance principle

This document records the visual target, confirmed implementation observations, defects reported during the Windows 10 trial, required repairs, and acceptance tests. The goal is to bring the existing MicBridgeAPO interface into close visual parity with the user's reference design while retaining its existing device-discovery, endpoint-verification, Apply/Detach, status, and global-bypass responsibilities.

A successful GitHub Actions build is necessary but is **not** proof of visual correctness or successful APO operation on Windows 10. Release acceptance requires both CI evidence and a real Windows 10 UI/runtime trial.

The reference images discussed in the project are the authority for exact visual comparison. Where this document does not state an exact pixel measurement or color, that value must be sampled/measured from the reference image before implementation; do not invent a replacement palette or layout.

## 2. Non-negotiable user decisions

The following are explicit exceptions to any attempt to reproduce the reference literally:

1. Keep the Arabic tab caption **«الحالة»**. Do not rename it to «حالة النظام».
2. Use square/custom **checkboxes**, not radio buttons or circular selection indicators, wherever the design calls for a checkbox.
3. Keep the application version beside the product name in the title bar, e.g. `MicBridge APO · 0.1.1-dev`.
4. Keep the requested Desktop shortcut named **`MicBridge APO.lnk`**.
5. Preserve the existing product identity and the two functional areas: device selection and status.
6. Do not attach or detach an APO merely because the UI starts, a tab changes, a device is selected, or the UI refreshes.

## 3. Target window composition

### 3.1 One unified window

The target is one application window with a shared rounded frame, shared title bar, and two real in-window pages/tabs:
- **اختيار الأجهزة**
- **الحالة**

Do not regress to two separate windows (a separate status window and device manager). The historical review identified a split implementation in which `MicBridgeDeviceManager.ps1` and `MicBridgeUI.ps1` could show separate windows; the desired result is a single unified shell with the two pages switched inside it.

### 3.2 Window chrome and frame

Required appearance:
- Dark navy/near-black base surface.
- Rounded outer corners consistent with the reference.
- Thin blue/cyan luminous perimeter, with restrained glow rather than a thick neon band.
- No visible white/default Windows form border, white TabControl edge, white page background, or default WinForms focus rectangle.
- Borderless/custom title-bar treatment, with the product title and version visible.
- No maximize button/icon.
- Window remains draggable from the title bar and behaves predictably on Windows 10.
- The glowing edge must remain aligned and clipped to the rounded window at all supported sizes; no gaps, clipped corners, flicker, or doubled outlines.

The current source already uses a borderless WinForms form, a custom rounded region, a custom paint pass for a blue perimeter, and a custom title-bar panel. This is a partial foundation, not proof that all native white surfaces or visual artifacts have been removed. Audit every child control and page surface.

### 3.3 Title bar

- Display the brand mark/icon at the left.
- Display **MicBridge APO** and the version on the same title line.
- Use a legible semibold face and high-contrast light text.
- Keep the title bar visually integrated with the main dark surface.
- No maximize control.
- Any close/minimize affordances must be custom-themed and must not reintroduce native white/gray chrome.
- Verify the title remains correct after packaging/version changes; avoid hard-coded version drift where the build metadata already provides an authoritative version.

## 4. Tab capsule

The tab selector must read as **one capsule/container**:
- Both tab buttons sit inside the same rounded capsule.
- The active tab is a blue gradient pill with a soft blue glow.
- The inactive tab is a dark navy pill/surface with no bright/light outline.
- The two buttons are aligned, balanced, and vertically centered within the capsule.
- No default WinForms TabControl border, white strip, page border, or native tab header is visible.
- Switching tabs changes only the visible page; it must not reset device selection, detach an APO, or trigger an install operation.
- Preserve the exact Arabic captions: «اختيار الأجهزة» and «الحالة».

Implementation direction: prefer a custom-drawn capsule with two themed buttons/panels over relying on the native TabControl header. If a TabControl remains as a page host, hide/neutralize its native header and border completely and prove this on Windows 10 at runtime.

## 5. Typography, colors, glow, and visual language

### 5.1 Typography
- Use a consistent UI font family and a deliberate hierarchy for title, section headings, card headings, values, supporting text, and button labels.
- Arabic text must render correctly (no mojibake, missing glyphs, clipping, or incorrect alignment).
- Maintain readable contrast and consistent font weights/sizes.
- Keep numeric telemetry and version strings aligned and legible.
- Verify at the actual Windows 10 DPI/scaling setting used during acceptance.

The current script uses Segoe UI / Segoe UI Semibold in several sizes. These are implementation observations, not a complete typography specification. Final sizes/weights should be measured against the reference.

### 5.2 Palette
Known target direction:
- Main canvas: very dark navy.
- Card surfaces: dark blue/teal/navy, separated from the canvas without white borders.
- Status card surface explicitly requested as **RGB(20, 39, 49)**.
- Active/primary controls: blue gradient with controlled glow.
- Positive/active state: green/teal accent.
- Warning/error state: distinct amber/red accent, used only when semantically justified.
- Main text: cool near-white; secondary text: muted blue-gray.
- Inactive controls: low-contrast dark surfaces with visible but restrained labels.

Do not replace the reference palette with arbitrary colors. The current source includes multiple colors such as RGB(8,14,27), RGB(10,18,34), RGB(22,32,51), and a custom checkbox palette. Treat these as current-source values to audit, not automatically approved target values.

### 5.3 Glow and borders
- Use a thin luminous blue outer frame.
- Use restrained glow around active tab/primary action and selected/active elements where shown in the reference.
- Avoid glow on every card/text element; preserve hierarchy.
- Inactive capsule segments and ordinary cards must not gain bright Windows-style borders.
- Focus/hover/pressed states must be custom and consistent, without native square focus rectangles.

## 6. Icons

Replace improvised text glyphs, emoji, ambiguous symbols, and inconsistent hand-drawn marks with a coherent icon set or consistent custom vector drawings.

Required semantic mapping:
- Brand/application: recognizable audio waveform/ECG mark.
- Device-selection tab/section: gear/settings mark where the reference uses it.
- Status tab/section: ECG/heartbeat mark where the reference uses it.
- Capture endpoint: microphone icon.
- Audio device/headset context: headphones icon where appropriate.
- Input/receive and output/transmit telemetry: distinct directional icons, clearly mapped to RX and TX.
- Refresh: circular refresh arrow.
- Apply: clear check/apply icon.
- Global bypass: unmistakable bypass/power/processing-state symbol, not a per-device checkbox.
- State indicator: green check only for verified active processing; warning/error symbols only for their corresponding states.

Icon rules:
- One consistent stroke weight, corner treatment, visual scale, and optical alignment.
- Use vector paths or a consistent icon font/resource; do not rely on glyphs that vary with system fonts.
- Every icon must remain crisp at the target DPI and must not be clipped.
- Add accessible text/tooltips where an icon alone could be ambiguous.
- The brand ECG mark in the title bar must not be confused with a live audio activity indicator.

## 7. Cards, buttons, spacing, and layout

### 7.1 Cards
- Rounded dark cards with consistent corner radii, padding, and internal spacing.
- The status card uses RGB(20,39,49).
- Cards must align to a common grid and consistent left/right margins.
- Use hierarchy through spacing, typography, and subtle surface contrast rather than white outlines.
- Avoid arbitrary fixed coordinates that cause overlaps, excessive blank space, or content falling below the visible window.
- Preserve a clear distinction between summary/status, endpoint identity, telemetry/metrics, and global controls.

### 7.2 Buttons
- Buttons use the reference's rounded/capsule geometry, gradient, glow, and state colors.
- Primary action must be visually distinct from secondary refresh/navigation actions.
- Hover, pressed, disabled, active, and inactive states must be designed and tested.
- Button labels must not be clipped or wrap unexpectedly in Arabic.
- The Apply button is hidden unless a valid microphone is selected, as required by the established UI behavior.
- Refresh is placed at the bottom-left of the device page, matching the reference.
- Do not use default Windows button borders/fills.

### 7.3 Dimensions and responsive placement
- Re-measure window size, page insets, tab capsule size, card bounds, button bounds, inter-card gaps, and typography from the reference image.
- Use a consistent layout grid/anchoring strategy so controls stay aligned when the available working area is shorter or DPI differs.
- Do not solve overflow by placing important controls below a long scroll region.
- The device list may scroll inside its own device-card/list region; the rest of the application should not acquire an unrelated global scrollbar unless the reference explicitly shows one.
- The custom scrollbar is limited to the device card/list area.
- Keep the global bypass control in a clearly visible, prominent location; it must not be hidden near the bottom of a long status page.

## 8. Page-specific content and behavior

### 8.1 Device selection page
- Enumerate Windows capture/recording endpoints, matching the Windows Recording Control Panel capture-device inventory.
- Auto-refresh device inventory every 2.5 seconds and provide a manual Refresh control.
- Show only active devices in the visible list.
- Retain the selected endpoint ID internally if it becomes disabled/disconnected, but hide its inactive card/checkbox from the active list.
- Selecting a device is a UI selection only: it must not change Windows settings, apply/detach APO, or alter endpoint registry properties.
- Device selection must be stable across refreshes when the same endpoint remains active.
- Use square themed checkboxes, never circular radio indicators.
- Apply is visible only when a valid microphone is selected.
- Apply performs the existing explicit endpoint verification and attach workflow; it must not silently execute during selection or refresh.
- Preserve the existing endpoint-ID validation and result messaging.
- The page must make it clear which microphone is selected and whether it is active/available.

### 8.2 Status page
- Preserve the tab caption **«الحالة»**.
- Show current endpoint identity and meaningful processing state, with cards/metrics arranged to match the reference.
- Status values must be for the currently selected endpoint only.
- Never read a stale status file from a previously selected endpoint when no endpoint is selected.
- Distinguish at least:
  - No microphone selected.
  - Selected endpoint active but APO not applied.
  - Endpoint disabled/disconnected/not present.
  - APO object/configuration not verified.
  - LockForProcess not verified.
  - Endpoint not observed in APOProcess.
  - Runtime heartbeat stale/missing.
  - Fresh TX/RX traffic and verified processing.
  - Explicit global bypass enabled/disabled.
- No green check unless the APO object exists/is configured, LockForProcess succeeded, the endpoint was observed in APOProcess, and the state is not DISABLED.
- Do not show a live waveform or “PROCESSING” unless both TX and RX data are fresh.
- Old status data must be visibly identified as stale, never presented as current activity.
- When no microphone is selected, show a neutral instructional state, not a stale-heartbeat warning.

### 8.3 Global Bypass
- This is a **global application processing control**, not a per-device checkbox.
- It applies to the program globally regardless of how many endpoints have APO processing attached.
- It must have unmistakable ON/OFF states with different meaningful colors/labels, matching the reference's button style and glow.
- Its state must be read from and written through the existing global control mechanism (`%ProgramData%\\MicBridgeAPO\\control.ini`, where applicable).
- Bypass must pass the original audio path; it must not detach APO, unregister COM, or modify endpoint registration.
- Switching tabs, selecting devices, refreshing, or opening the application must not unexpectedly toggle it.
- Display the actual persisted global state, not a local UI-only assumption.
- Keep it visible without requiring the user to scroll to the bottom of the status page.

## 9. Confirmed current implementation observations

The following observations were made from the source at the time of review; they describe the current implementation, not the target:
- The current UI script is `clean/ui/MicBridgeDeviceManager.ps1`.
- The current form is borderless and uses a custom rounded region and custom painted blue perimeter.
- A custom title-bar panel exists and displays `MicBridge APO · 0.1.1-dev`.
- The form's maximize box is disabled.
- The source contains a custom-drawn square checkbox class (`MicBridge.ThemedCheckBox`).
- The source uses WinForms controls and custom painting; therefore every nested control must be checked for default Windows surfaces/borders/focus artifacts.
- The status page has used fixed-position controls and a long vertical scroll region. A previous source review found the global control card at Y=671 with height 94 and a status scroll extent of 875; this explains why the user could not initially find the global bypass control.
- The source includes a global control card captioned «التحكم بالمعالجة» and a global toggle whose text changes with the global enabled state.
- The source uses several hand-drawn/custom icon treatments. These need a coherent icon audit rather than isolated cosmetic tweaks.
- The source has a custom native-scrollbar helper; verify that it is applied only to the device list/card.
- The script uses Segoe UI-family fonts and multiple hard-coded colors. These require comparison with the reference image.
- The source's current dimensions and fixed coordinates must be reviewed against the reference and tested at the actual Windows working-area size.

## 10. Windows 10 trial findings and repair requirements

### 10.1 Arabic PowerShell parsing/encoding failure
Observed during the installed UI trial: a ParserError occurred around line 728 with corrupted Arabic text (mojibake). Re-saving the script as UTF-8 with BOM allowed the UI to open in the user's environment. Treat this as a confirmed compatibility defect that needs a permanent packaging/source rule:
- Keep Arabic PowerShell source encoded as UTF-8 with BOM for Windows PowerShell 5.1.
- Add a CI check that verifies the BOM and validates PowerShell syntax under the supported PowerShell runtime.
- Verify the installed artifact, not only the repository working copy.
- Include Arabic UI string smoke checks to detect corrupted text.

### 10.2 No-selection state showed stale runtime warning
Observed after the user removed the temporarily selected VoiceMeeter device: the status card still displayed an engine-update/heartbeat warning and old status-file data despite there being no selected microphone.
Required behavior:
- No selection must short-circuit status refresh before reading any endpoint status file.
- Clear current endpoint/runtime flags and TX/RX/wave activity.
- Hide the connected badge.
- Display «الحالة: لم يتم اختيار ميكروفون» and a short instruction to choose a microphone.
- Do not label this neutral state as a warning or error.
- The PR #11 change adds an explicit no-selection branch; it still requires runtime verification on Windows 10.

### 10.3 Global bypass was not discoverable
The user could not find the Bypass button. Source review found the control card lower in the status page (previously Y=671, card height 94, scroll extent 875).
Required behavior:
- Reposition the control prominently according to the reference.
- Keep it visible at the normal window size without scrolling.
- Verify the control label, state, color, glow, and actual global behavior.
- Do not confuse it with device selection checkboxes.

### 10.4 Desktop shortcut missing
The first installed version did not provide the requested Desktop shortcut.
Required behavior:
- First installation creates/updates `MicBridge APO.lnk` on the current user's Desktop.
- In-place update refreshes the shortcut target, working directory, and icon after updating the installed files.
- Shortcut target launches Windows PowerShell 5.1 with `-NoProfile -File` and the installed `MicBridgeDeviceManager.ps1`.
- Working directory is `%ProgramFiles%\\MicBridgeAPO`.
- Use the installed product icon resource where available; do not assume `MicBridgeClean.exe,0` is the final icon until verified.
- Log shortcut creation/update and report a clear error if the Desktop folder or UI script is unavailable.
- Do not create the shortcut in LocalAppData or another fallback folder.
- Verify shortcut existence and launch behavior on Windows 10 after install and after update.

### 10.5 Runtime status freshness and endpoint semantics
Observed UI message included stale status-file data and an engine heartbeat that did not refresh. The UI must not infer a live engine from file existence alone.
Required:
- Match each status record to the selected endpoint ID.
- Validate timestamp/freshness before showing runtime status.
- Separate missing status, stale status, endpoint mismatch, and runtime not observed.
- Only show current TX/RX and waveform when the values are fresh and belong to the selected endpoint.
- Log the reason for each state transition without flooding the audio real-time callback.

## 11. Installer/update and project boundaries

- Application install location remains `C:\\Program Files\\MicBridgeAPO`.
- ProgramData is allowed for settings, state, and logs.
- Do not use LocalAppData anywhere in the new structure.
- Logs remain under `%ProgramData%\\MicBridgeAPO\\Logs`.
- The Desktop shortcut is a user-shell link, not an application-data store.
- First installation must not automatically attach APO or change COM/endpoint registration.
- Update replaces the approved application files and preserves ProgramData settings/device state.
- No TEMP fallback for logs or runtime state.
- Do not reintroduce receipts, provenance, old security/protection mechanisms, endpoint ACL manipulation, or unrelated Windows audio policy changes.
- Keep the exact MicBridge APO CLSID and existing endpoint lifecycle rules.
- No local build: use GitHub Actions only.

## 12. Implementation work breakdown

### Phase A — Reference measurement and UI inventory
1. Identify the canonical target and current screenshots in the repository/project records.
2. Record target window dimensions, tab capsule bounds, card bounds, margins, radii, typography, colors, and icon dimensions.
3. Inventory every current control and map it to its intended target element.
4. Mark each mismatch as geometry, color, typography, icon, native chrome, state presentation, or behavior.
5. Do not implement arbitrary dimensions before this inventory is complete.

### Phase B — Window shell and navigation
1. Stabilize the rounded borderless window and title bar.
2. Remove all native white/gray surfaces and unwanted focus rectangles.
3. Implement the single capsule tab selector with the active gradient/glow state.
4. Ensure tab switching does not alter device/APO state.
5. Test resize, drag, DPI, and clipping.

### Phase C — Page layout and visual components
1. Rebuild card and button placement from measured reference geometry.
2. Apply approved palette and typography consistently.
3. Replace mismatched icons with a coherent vector icon set.
4. Keep the device-list scrollbar confined to the device list.
5. Move global bypass to the prominent target location.
6. Keep Apply hidden unless a microphone is selected.
7. Verify all Arabic labels and text alignment.

### Phase D — State correctness and Windows defects
1. Verify no-selection neutral state.
2. Verify disabled/disconnected/removed endpoint behavior.
3. Verify fresh/stale/missing status distinctions.
4. Verify APO object, LockForProcess, APOProcess, and DISABLED gating.
5. Verify TX/RX freshness gating for waveform/PROCESSING.
6. Verify global bypass persists and passes original audio without detach.
7. Verify diagnostics and logs remain outside the audio real-time callback.

### Phase E — Installer and shortcut
1. Create/update the Desktop shortcut on first install.
2. Refresh it on in-place update.
3. Verify target, arguments, working directory, and icon.
4. Verify failure reporting and logs.
5. Verify no LocalAppData/TEMP fallback is introduced.

### Phase F — CI and Windows acceptance
1. Add/retain tests for PowerShell syntax and UTF-8 BOM.
2. Add regression tests for no-selection, stale status, endpoint matching, global bypass, and control visibility/layout invariants where practical.
3. Do not weaken existing tests to make CI pass.
4. Run GitHub Actions only; inspect the full failing job logs before making follow-up changes.
5. Install the resulting artifact on Windows 10 and inspect both tabs visually against the reference.
6. Test no selected device, one active mic, disabled/disconnected mic, Apply, bypass ON/OFF, refresh, and shortcut launch.
7. Capture screenshots and logs for review.
8. A green CI result alone does not close the work.

## 13. Acceptance checklist

### Visual
- [ ] One unified window, not two separate windows.
- [ ] Rounded dark window with thin blue luminous border.
- [ ] No white Windows frame, TabControl strip, page border, or default control surfaces.
- [ ] Title reads MicBridge APO with version beside it.
- [ ] No maximize icon.
- [ ] Two tabs inside one capsule.
- [ ] Active tab blue gradient/glow; inactive tab dark with no bright outline.
- [ ] Tab captions remain «اختيار الأجهزة» and «الحالة».
- [ ] Square checkboxes, never circular selectors.
- [ ] Correct ECG/gear/microphone/headphone/refresh/TX/RX/apply/bypass icon semantics.
- [ ] Palette, typography, card surfaces, radii, dimensions, spacing, and button shapes match measured reference.
- [ ] Status card surface is RGB(20,39,49).
- [ ] Global bypass is visible without scrolling.
- [ ] Refresh is bottom-left on the device page.
- [ ] Scrollbar is confined to the device list.
- [ ] Apply appears only with a valid selected microphone.
- [ ] No clipping, overlap, white artifacts, broken Arabic, or DPI-related layout defects.

### Functional
- [ ] Device inventory refreshes every 2.5 seconds and manually.
- [ ] Selection alone never changes Windows or attaches/detaches APO.
- [ ] Only active endpoints appear in the visible list.
- [ ] No selection produces a neutral instructional state.
- [ ] Stale data never appears as live data.
- [ ] Green check requires all APO/lock/process/state checks.
- [ ] Waveform/PROCESSING requires fresh TX and RX.
- [ ] Global bypass is global, persistent, and does not detach APO.
- [ ] Tab changes and refresh do not toggle bypass or change endpoint state.
- [ ] Desktop shortcut exists after install and update and launches the installed UI.
- [ ] Logs explain failures and state transitions.

### Build and release
- [ ] GitHub Actions build and tests pass.
- [ ] Existing tests are not weakened.
- [ ] The exact built artifact is installed on Windows 10.
- [ ] Both tabs are visually compared with the canonical reference screenshots.
- [ ] Windows runtime behavior and shortcut are verified.
- [ ] No LocalAppData, TEMP fallback, receipts, or legacy security/protection mechanisms have been added.

## 14. Open measurement items

The following values must be taken from the canonical reference image before claiming pixel-level parity:
- Window width/height and corner radius.
- Title-bar height, icon size, title baseline, and spacing.
- Tab capsule width/height, inner padding, segment widths, and active glow.
- Card positions, widths/heights, corner radii, and internal padding.
- Button sizes, gradient endpoints, border/glow thickness, and label typography.
- Exact target color values for canvas, cards, inactive tab, active tab, primary button, secondary text, and status colors.
- Icon source, stroke width, and exact bounding boxes.
- Device-card scrollbar width and thumb/track appearance.

Do not invent these measurements. The user-provided reference images remain the final authority.

## 15. Current PR note

PR #11 currently contains the initial no-selection state fix, UTF-8 BOM change, and Desktop shortcut creation/update. It does **not** implement the full visual-parity scope described here. The PR remains a draft and must not be represented as release-ready until the remaining work and Windows acceptance checklist are completed.
