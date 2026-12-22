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


---

# الملحق A — المواصفة البصرية الرقمية للصورة المرجعية المعتمدة
**الحالة:** مرجع بصري ملزم للتنفيذ والمراجعة والاختبارات  
**مصدر القياس:** الصورة التي أعاد المستخدم رفعها في محادثة 2026-12-22، بدقة أصلية 1536×1024 بكسل.  
**قاعدة القياس:** القياسات التالية مستخرجة من حدود العناصر الظاهرة في الصورة. هي نسب/حدود مرجعية وليست أحجام بكسل يجب نسخها حرفيًا إلى نافذة مختلفة الأبعاد. عند اختلاف حجم النافذة، تُحافظ الواجهة على النسب والمحاذاة والتوازن البصري.  
**نافذة التطبيق المرجعية داخل الصورة:** كل نافذة تقارب 728×972 بكسل؛ مساحة المحتوى الفعلية تبدأ بعد شريط العنوان. الصورة تعرض النافذتين جنبًا إلى جنب: الحالة يسارًا واختيار الأجهزة يمينًا.

## A1. ترتيب الأولويات وقواعد المطابقة

1. الصورة هي المرجع البصري الأعلى أولوية لكل ما لم يستثنه المستخدم صراحةً.
2. المطلوب إصلاح الواجهة الحالية، لا إعادة بنائها أو استبدال بنيتها الوظيفية.
3. تطابق النسب، الترتيب، المحاذاة، المسافات، الألوان، الخطوط، الأيقونات، الحواف، التدرجات، التوهج، وحالات العناصر أهم من التطابق الحرفي لأعداد البكسلات.
4. لا يجوز نقل بطاقة أو حذفها أو إضافة بطاقة/قسم غير ظاهر في المرجع بحجة التحسين أو التبسيط.
5. لا يجوز حل اختلاف المقاسات بإضافة تمرير عام. صفحة «الحالة» لا تحتوي على Scroll؛ التمرير مسموح داخل قائمة الأجهزة فقط.
6. تبقى بطاقة Bypass كاملة ومرئية في صفحة «الحالة» عند حجم النافذة الاعتيادي، كما في المرجع.
7. لا تغيّر القياسات أو التخطيط قبل ربط كل عنصر حالي بعنصره المقابل في هذه المواصفة.
8. لا تُستنتج حالة تشغيل حقيقية من اللون أو الشكل وحده؛ الرسم يعرض الحالة، والمنطق الوظيفي الحالي يحدد صحتها.
9. لا تُستخدم رموز نصية أو Emoji بدل الأيقونات المرسومة/المتجهة.
10. لا يُسمح بتغيير سلوك الأجهزة أو APO أو Bypass أثناء إصلاح المظهر.

## A2. استثناءات المستخدم الصريحة — تتقدم على الصورة

- الاحتفاظ بمربعات الاختيار المربعة (Checkboxes) الموجودة في التصميم الحالي بدل الدوائر الظاهرة في صفوف الأجهزة بالصورة.
- تسمية تبويب الحالة هي **«الحالة»**، وليس «حالة النظام».
- إضافة رقم إصدار البرنامج بجوار **MicBridge APO** في شريط العنوان، على السطر نفسه وبنفس عائلة/وزن خط العنوان مع حجم أصغر قليلًا.
- لا تغيّر هذه الاستثناءات أي تفاصيل أخرى من الصورة.

## A3. نظام الإحداثيات والنسب

حدود النافذة اليسرى في الصورة تقريبًا: x=30..758 وy=22..994. حدود النافذة اليمنى تقريبًا: x=781..1513 وy=22..994. لذلك يُقاس كل عنصر محليًا من الركن العلوي الأيسر لنافذته، وتُحوّل قيمه إلى نسب من عرض/ارتفاع النافذة.

| الخاصية | المرجع التقريبي |
|---|---:|
| نسبة عرض النافذة إلى ارتفاعها | 0.75 |
| هامش المحتوى الأفقي في صفحة الحالة | نحو 3.8% من عرض النافذة |
| عرض البطاقات الرئيسية | نحو 92.5% من عرض النافذة |
| المسافة الرأسية بين شريط العنوان وكبسولة التبويبات | نحو 4.5% من ارتفاع النافذة |
| عرض كبسولة التبويبات | نحو 77% من عرض النافذة |
| ارتفاع كبسولة التبويبات | نحو 6.8% من ارتفاع النافذة |
| نصف قطر زوايا النافذة | كبير وواضح؛ قرابة 3.5–4% من عرضها |
| نصف قطر البطاقات | متوسط/كبير ومتناسق؛ لا زوايا حادة |
| نسبة المسافة بين البطاقات إلى ارتفاع البطاقة | صغيرة وثابتة بصريًا |

**تنبيه القياس:** النافذة المثبتة لدى المستخدم تقارب 690×970 بكسل. لا تُفرض عليها أبعاد الصورة 728×972. تُستخدم النسب أعلاه، ثم تُضبط المسافات الداخلية حتى لا تتزاحم النصوص أو تُقص البطاقات. لا تُصغّر الخطوط أو الأيقونات عشوائيًا لتعويض فرق العرض.

## A4. الهيكل المشترك للنافذة

### A4.1 الإطار والخلفية
- نافذة واحدة موحدة لكل تبويب، بلا إطار Windows افتراضي ظاهر.
- خلفية شديدة القتامة من عائلة Navy/Blue-black، ليست سوداء خالصة.
- إطار خارجي أزرق/سماوي رفيع ومضيء، مع توهج ناعم خارج الحد.
- الزوايا الخارجية مستديرة بوضوح، والإطار يتبع الانحناء بلا انقطاع أو زوايا مربعة.
- التوهج أقوى قليلًا عند الحافة الزرقاء لكنه لا يتحول إلى شريط سميك.
- لا تظهر خلفية بيضاء أو رمادية افتراضية حول الصفحات أو عناصر WinForms.

### A4.2 شريط العنوان
- ارتفاعه يقارب 6.5–7% من ارتفاع النافذة.
- شعار التطبيق في أقصى اليسار: دائرة زرقاء متدرجة/مضيئة بداخلها موجة ECG/نبض بيضاء وسماوية.
- اسم **MicBridge APO** بخط Sans حديث، أبيض/أزرق فاتح، وزن Semibold/Bold.
- رقم الإصدار بجوار الاسم على نفس خط الأساس؛ أصغر قليلًا ولا ينافس الاسم.
- زر التصغير شرطة أفقية رفيعة، وزر الإغلاق X رفيع بلون أزرق رمادي فاتح.
- لا يوجد زر تكبير أو مربع Maximize.
- الخلفية متصلة بصريًا بالخلفية العامة؛ لا شريط عنوان Windows منفصل.
- الأيقونة والعنوان وأزرار النافذة متوازنة رأسيًا في منتصف الشريط.

### A4.3 كبسولة التبويبات
- حاوية واحدة عريضة مستديرة بالكامل، خلفيتها Navy أفتح قليلًا من الخلفية العامة.
- التبويبان متساويا الوزن البصري، وكل منهما يحتل قرابة نصف الحاوية.
- التبويب النشط: كبسولة زرقاء متدرجة من أزرق متوسط إلى أزرق أكثر سطوعًا، مع توهج أزرق ناعم حولها.
- التبويب غير النشط: سطح داكن هادئ، بلا إطار أبيض/فاتح وبلا توهج نشط.
- الأيقونة إلى جوار النص داخل كل تبويب، وكلاهما بمحاذاة وسطية.
- تبويب الأجهزة: أيقونة ترس Gear بيضاء/زرقاء فاتحة ونص «اختيار الأجهزة».
- تبويب الحالة: أيقونة ECG/نبض بيضاء/زرقاء فاتحة ونص «الحالة» (استثناء التسمية).
- لا يظهر أي حد أو شريط TabControl أصلي.

## A5. صفحة «الحالة» — الصفحة اليسرى في الصورة

### A5.1 الترتيب الرأسي الملزم
ترتيب العناصر من أعلى إلى أسفل:
1. كبسولة التبويبات.
2. بطاقة حالة المعالجة الكبيرة.
3. بطاقة الميكروفون الذي طُبق عليه APO.
4. صف أول من بطاقتي قياس: إرسال الميكروفون وReaStream.
5. صف ثانٍ من بطاقتي قياس: مرور الصوت عبر APO وجودة الاتصال.
6. بطاقة التحكم بالمعالجة (Global Bypass) في الأسفل.
7. لا توجد بطاقة مراقبة اتصال إضافية، ولا Footer أو بطاقة معلومات زائدة في هذه الصفحة.

### A5.2 بطاقة حالة المعالجة العليا
- بطاقة عريضة تقارب 92.5% من عرض النافذة.
- تبدأ أسفل كبسولة التبويبات مع فراغ متوسط.
- سطح البطاقة أخضر/أزرق شديد القتامة، أغمق قليلًا من البطاقات المحايدة.
- حد رفيع أخضر/تركوازي مع توهج محيطي خفيف عندما تكون المعالجة نشطة.
- في اليسار: أيقونة ميكروفون كبيرة سماوية داخل حلقتين دائريتين خضراوين/تركوازيتين؛ الحلقة الخارجية أضعف توهجًا والداخلية أوضح.
- الأيقونة ليست Emoji ولا glyph؛ ميكروفون مرسوم بخط متصل سميك ذي نهايات مستديرة.
- في الجزء الأيمن: عنوان حالة كبير باللون الأخضر النعناعي، مثال الصورة «المعالجة نشطة».
- بجوار العنوان شارة خضراء على شكل كبسولة مكتوب فيها «متصل» وبداخلها دائرة تحقق.
- أسفل العنوان سطر توضيحي واحد/سطرين كحد أقصى، بلون أبيض مزرق ثانوي.
- في أسفل البطاقة موجة صوتية أفقية ممتدة بعرض البطاقة تقريبًا؛ أعمدة/خطوط رأسية متفاوتة الارتفاع بالأزرق السماوي والأزرق ثم الأخضر/التركوازي باتجاه اليمين، مع توهج منخفض.
- الموجة عنصر بصري سفلي داخل البطاقة، لا تلامس النص أو الأيقونة ولا تخرج من حدود البطاقة.
- عندما لا توجد بيانات صوتية حديثة، لا تُعرض الموجة النشطة ولا يُدّعى PROCESSING؛ يتغير لون/نص الحالة إلى الحالة الصحيحة مع الحفاظ على نفس الهيكل.

### A5.3 بطاقة الميكروفون المطبق عليه APO
- بطاقة أفقية واحدة بعرض البطاقات الرئيسية وارتفاع يقارب نصف ارتفاع بطاقة الحالة العليا.
- خلفية أزرق/رمادي داكن، وحد خفيف غير أبيض، وزوايا مستديرة.
- يسارها أيقونة Headphones بلون أزرق رمادي فاتح، مرسومة بخط واضح.
- في الوسط عنوان عربي واضح يشرح أن هذا هو جهاز الميكروفون المطبق عليه APO.
- تحته اسم الجهاز بالإنجليزية/اسم endpoint، بمحاذاة يمينية للنص العربي كما في الصورة.
- أقصى اليمين دائرة/شارة تحقق خضراء مضيئة عند تحقق شروط APO الحقيقية فقط.
- لا تُظهر شارة نجاح خضراء اعتمادًا على عملية Apply قديمة أو حالة مخزنة فقط.

### A5.4 بطاقات القياسات الأربع
- أربع بطاقات مستقلة، في شبكة 2×2، بعرض متساوٍ تقريبًا.
- كل صف يحتوي فجوة وسطية ضيقة؛ والفجوات الخارجية متوازنة مع هامش البطاقات الرئيسية.
- الصف الأول أعلى قليلًا/أطول من الصف الثاني بسبب سطر حالة إضافي في كل بطاقة.
- الخلفيات Navy متفاوتة قليلًا بين البطاقات، دون حدود بيضاء.
- زوايا مستديرة موحدة، وتباين سطحي خفيف، وتوهج منخفض جدًا أو معدوم عند الحواف غير النشطة.
- الأيقونات كبيرة نسبيًا مقارنة بالنص، وتوضع في الطرف الخارجي لكل بطاقة؛ النص بمحاذاة اليمين.
- عنوان القياس بخط أبيض/أزرق فاتح Semibold؛ القيمة أو الحالة بخط أكبر/أثقل.
- حالة النجاح نقطة خضراء صغيرة مضيئة بجوار وصف الحالة.

**البطاقة 1 — إرسال الميكروفون**
- أيقونة سهم صاعد أخضر، بخط عريض ونهايات مستديرة.
- عنوان «إرسال الميكروفون».
- قيمة عددية كبيرة (عداد TX)، ثم وصف نجاح/حزم أسفلها مع نقطة خضراء.
- لا تكتب قيمة ثابتة من الصورة؛ القيمة حية من القياس.

**البطاقة 2 — استقبال ReaStream**
- أيقونة سهم هابط أزرق.
- عنوان «استقبال ReaStream».
- قيمة عددية كبيرة (عداد RX)، ثم وصف نجاح/حزم أسفلها مع نقطة خضراء.

**البطاقة 3 — مرور الصوت عبر APO**
- أيقونة أعمدة/موجات صوتية رأسية باللون الأزرق/البنفسجي.
- عنوان «مرور الصوت عبر APO».
- الحالة أسفل العنوان، مثل «نشط»، بلون أبيض واضح وبجوارها نقطة خضراء عند تحقق الحالة.

**البطاقة 4 — جودة الاتصال**
- أيقونة أعمدة إشارة خضراء متزايدة الارتفاع.
- عنوان «جودة الاتصال».
- قيمة وصفية مثل «جيدة» أسفل العنوان، مع نقطة خضراء عند صحة الحالة.

### A5.5 بطاقة التحكم بالمعالجة — Global Bypass
- بطاقة رئيسية عريضة في أسفل صفحة الحالة، ظاهرة بالكامل دون تمرير.
- خلفية زرقاء/رمادية داكنة أفتح قليلًا من الخلفية العامة، مع حد رفيع أزرق رمادي وزوايا مستديرة كبيرة.
- عنوان مركزي أعلى البطاقة: «التحكم بالمعالجة».
- زر رئيسي عريض على شكل كبسولة، يحتل معظم عرض البطاقة، مع هامش داخلي متساوٍ.
- الزر في حالة تشغيل المعالجة: تدرج أزرق واضح من أزرق أعمق إلى أزرق سماوي، توهج أزرق محيطي، وحد رفيع مضيء.
- أيقونة Pause بيضاء يسار النص في حالة تشغيل المعالجة؛ وعند Bypass يتغير الرمز/النص إلى تشغيل/Play وفق الحالة.
- النص في الحالة النشطة يعبّر عن إيقاف المعالجة وتمرير الصوت الأصلي. وفي حالة Bypass يعرض إجراء تشغيل المعالجة.
- أسفل الزر سطر مساعدة صغير بمحاذاة يمين/وسط بحسب الاتجاه، مع أيقونة معلومات زرقاء صغيرة في الطرف.
- Bypass تحكم عام واحد للبرنامج كله، وليس Checkbox لكل جهاز.
- لا يتسبب التبديل في فصل APO أو إلغاء تسجيل COM أو تغيير تسجيل endpoint؛ هو تبديل مسار المعالجة العام فقط.
- لا تُخفى البطاقة أسفل حدود النافذة، ولا تُقتطع، ولا تحتاج إلى Scroll.

## A6. صفحة «اختيار الأجهزة» — الصفحة اليمنى في الصورة

### A6.1 الترتيب الرأسي الملزم
من أعلى إلى أسفل:
1. كبسولة التبويبات.
2. بطاقة تعريف/تعليمات كبيرة.
3. شريط عنوان قائمة أجهزة الالتقاط المكتشفة مع شارة عدد الأجهزة.
4. قائمة الأجهزة.
5. بطاقة التحقق من جاهزية الجهاز.
6. زر تطبيق المعالجة على الجهاز.
7. زر/رابط تحديث القائمة في أسفل اليسار.
- لا تضف بطاقة مراقبة اتصال أو أي بطاقة لا تظهر في الصورة.

### A6.2 بطاقة التعريف والتعليمات
- بطاقة عريضة داكنة، ارتفاعها يقارب 18–19% من ارتفاع النافذة.
- أيقونة Headphones زرقاء كبيرة في اليسار داخل حلقة زرقاء متوهجة.
- عنوان عربي كبير وواضح في يمين البطاقة: «اختر الميكروفون».
- تحته نص إرشادي من سطرين تقريبًا: يطلب تحديد جهاز الالتقاط والتحقق من صلاحيته قبل تطبيق المعالجة.
- خلفية البطاقة أزرق داكن مائل للرمادي، دون حد أبيض؛ زوايا مستديرة كبيرة.
- النص بمحاذاة اليمين، مع مسافة تنفس واضحة حول الأيقونة والعنوان.

### A6.3 شريط قائمة الأجهزة
- شريط أفقي داكن بحد خفيف وزوايا مستديرة، بعرض القائمة.
- عنوان في اليسار/الجزء العلوي حسب RTL: «أجهزة الالتقاط المكتشفة».
- شارة عدد الأجهزة على الطرف المقابل، كبسولة زرقاء داكنة تتضمن الرقم وكلمة «أجهزة».
- لا تجعل الشريط بطاقة كبيرة مستقلة عن القائمة.

### A6.4 صفوف الأجهزة
- قائمة عمودية من صفوف عريضة، متقاربة المسافات.
- خلفية الصف غير المحدد: Navy/Slate داكنة، بحد غير بارز وزوايا مستديرة.
- أيقونة الميكروفون/السماعة على اليسار، بلون أزرق رمادي فاتح.
- اسم الجهاز بخط أبيض واضح، Semibold، ويمكن أن يكون إنجليزيًا.
- وصف نوع الجهاز/الاتصال أسفل الاسم بخط أصغر ولون أزرق رمادي.
- عنصر الاختيار في الطرف الأيمن: **Checkbox مربع حسب استثناء المستخدم**، لا دائرة Radio كما في الصورة.
- الصف المحدد: حد أخضر/تركوازي واضح، توهج أخضر خارجي خفيف، خلفية داكنة مائلة للأخضر، وأيقونة ميكروفون خضراء.
- شارة «محدد» خضراء على شكل كبسولة، مع علامة تحقق داخل دائرة.
- لا تجعل الصف المحدد أخضر بالكامل؛ اللون الأخضر يقتصر على الإطار/التوهج/الأيقونة/شارة الاختيار.
- ارتفاع الصفوف متساوٍ، والنصوص والأيقونات على خطوط محاذاة ثابتة.
- لا تُظهر أجهزة غير نشطة في القائمة المرئية؛ لا تغيّر سلوك الاحتفاظ بالمعرّف الداخلي عند تعطيل الجهاز.
- لا يؤدي النقر على الصف/Checkbox إلى تطبيق APO أو فصله أو تغيير إعدادات Windows.

### A6.5 التمرير
- التمرير محصور في مساحة قائمة الأجهزة فقط عند الحاجة.
- لا يظهر Scrollbar عام للنافذة أو الصفحة.
- لا تُزاح بطاقة التحقق أو زر Apply أو زر Refresh بسبب تمرير القائمة.
- لا يظهر شريط تمرير في الصورة المرجعية عندما تكون القائمة قصيرة بما يكفي؛ عند تعدد الأجهزة يظهر داخل القائمة فقط.

### A6.6 بطاقة التحقق
- بطاقة أفقية عريضة أسفل قائمة الأجهزة.
- خلفية أخضر/تركوازي داكن، وحد أخضر رفيع وتوهج خفيف.
- دائرة تحقق خضراء كبيرة في الجزء الأيسر/الوسطي، بداخلها علامة سوداء/داكنة واضحة.
- عنوان نجاح أخضر فاتح: «تم التحقق بنجاح».
- وصف أبيض/أزرق فاتح أسفل العنوان: «الجهاز جاهز للتطبيق».
- البطاقة لا تظهر نجاحًا إلا إذا انتهى تحقق الجهاز فعليًا؛ حالات الفشل/الانتظار تستخدم نفس هندسة البطاقة مع لون ورسالة مناسبين دون ادعاء نجاح.

### A6.7 زر تطبيق المعالجة
- زر أخضر نعناعي عريض جدًا على شكل كبسولة، تحت بطاقة التحقق مباشرة.
- تدرج أخضر/تركوازي من أفتح يسارًا إلى أغمق قليلًا يمينًا أو وفق اتجاه التدرج الظاهر.
- توهج أخضر خارجي ناعم، وحافة مضيئة رفيعة.
- نص مركزي داكن/أسود واضح مع علامة Check: «تطبيق المعالجة على الجهاز».
- يظهر فقط عند وجود ميكروفون صالح محدد وفق قواعد السلوك المعتمدة.
- لا يظهر في حالة عدم اختيار جهاز صالح.

### A6.8 تحديث القائمة
- في أسفل يسار الصفحة.
- أيقونة Refresh دائرية زرقاء فاتحة، بحجم واضح.
- بجانبها النص «تحديث القائمة» بلون أزرق رمادي فاتح.
- مظهر رابط/زر ثانوي هادئ؛ لا ينافس زر Apply الأخضر.
- التحديث اليدوي يعمل إلى جانب التحديث التلقائي كل 2.5 ثانية.

## A7. نظام الألوان الرقمي

الصورة المعروضة RGB وليست ملف تصميم متعدد الطبقات. القيم التالية عيّنات لونية تقريبية من الصورة، ويجب استخدامها كنقاط مرجعية/عائلات لونية ثم ضبطها عند أخذ عينة من الموضع نفسه؛ لا تُعامل كل عينة على أنها لون Solid وحيد، لأن بعض العناصر تستخدم Gradient وAlpha glow.

| الاستخدام | اللون/العائلة المرجعية | ملاحظة |
|---|---|---|
| خلفية خارجية/Canvas | Navy أسود مزرق، عينات قرب #0B1220 إلى #131B31 | تجنب الأسود الخالص |
| سطح النافذة | #0A1220 تقريبًا | متصل بالخلفية |
| بطاقات عامة | #192133 إلى #202A3D تقريبًا | تباين خفيف مع الخلفية |
| بطاقة الحالة العليا | أخضر/أزرق شديد القتامة | مرجع التنفيذ الحالي المطلوب RGB(20,39,49) |
| Active blue | #0F6EF0 إلى #1C78F5 تقريبًا | تدرج للتاب/الزر |
| Blue glow | أزرق سماوي/ملكي مع Alpha منخفض | لا يتحول إلى إطار سميك |
| Cyan icon | #20BCEB تقريبًا | ميكروفون/ECG |
| Active green | #19D58D إلى #35E5A7 تقريبًا | نجاح/تحديد/تطبيق |
| Deep green surface | #063A35 إلى #0B302D تقريبًا | بطاقة الحالة/التحقق |
| Main text | #EAF1FF تقريبًا | أبيض بارد، ليس أبيضًا ناصعًا دائمًا |
| Secondary text | #AAB8D0 تقريبًا | أزرق رمادي |
| Inactive icon | #8D9FBE تقريبًا | أزرق رمادي منخفض |
| Window controls | #AAB8CF تقريبًا | رفيعة وهادئة |

### قواعد اللون والتدرج
- الأزرار النشطة تستخدم Gradient؛ لا تستبدله بلون مسطح.
- التوهج يتكون من طبقة شفافة/ناعمة خارج الشكل، لا من حد صلب عريض.
- حدود البطاقات المحايدة خافتة؛ لا تستخدم حدودًا بيضاء.
- الأخضر يدل على نجاح/تحديد/نشاط مثبت، لا لمجرد أن هناك جهازًا محددًا.
- الأزرق يدل على التنقل والإجراء الأساسي والهوية.
- الألوان الثانوية لا تقلل قابلية قراءة النص العربي.
- لا تُستخدم قيمة اللون من عينة مضاءة/متوهجة لملء كامل البطاقة؛ خذ عينة من مركز السطح بعيدًا عن التوهج.

## A8. الخطوط والتعامل مع العربية

- عائلة الخط: Sans حديثة متوافقة مع Windows، والمظهر أقرب إلى Segoe UI/Segoe UI Semibold أو بديل متاح يحقق نفس الشكل.
- العنوان الرئيسي وشريط العنوان: Semibold/Bold.
- عناوين البطاقات: Semibold.
- القيم الرقمية: Bold/Semibold، أكبر من الوصف.
- الوصف: Regular، أفتح/أهدأ لونًا.
- النص العربي RTL ومحاذاة يمين في محتوى البطاقات، بينما العناوين المركزية والأزرار في المنتصف.
- النصوص الإنجليزية لأسماء الأجهزة لا تُقلب أو تُجزّأ بسبب RTL؛ يجب الحفاظ على ترتيبها الطبيعي.
- يجب دعم الأرقام والرموز داخل النص العربي من دون تداخل أو انعكاس.
- لا تستخدم أحجام خط ثابتة فقط؛ حافظ على نسب الهرمية عند اختلاف عرض النافذة.
- لا تسمح بقصّ الحروف أو نزول النص إلى سطر غير مقصود.
- ملف PowerShell الذي يحتوي نصوصًا عربية يجب أن يظل UTF-8 مع BOM لدعم Windows PowerShell 5.1.

## A9. قاموس الأيقونات — الشكل، الاتجاه، اللون، والاستخدام

كل الأيقونات متجهة/مرسومة بخط متناسق، لا Emoji ولا رموز خط النظام. سمك الخط متوسط إلى سميك مع نهايات مستديرة حيث يناسب.

| الأيقونة | الشكل المطلوب | اللون/الموضع | الوظيفة |
|---|---|---|---|
| شعار التطبيق | دائرة زرقاء مع موجة ECG بيضاء/سماوية | شريط العنوان | هوية المنتج |
| Gear | ترس واضح بسنون منتظمة ومركز دائري | تبويب الأجهزة | اختيار الأجهزة |
| ECG | خط نبض مع قمة/هبوط واضح | تبويب الحالة | صفحة الحالة |
| Microphone الكبير | كبسولة ميكروفون مع قوس وحامل وقاعدة | بطاقة الحالة العليا | حالة الميكروفون |
| Headphones | قوس سماعة مع وسادتين جانبيتين | بطاقة APO/صف الجهاز/بطاقة التعليمات | جهاز صوت |
| TX/Upload | سهم رأسي لأعلى، ساق عريضة ورأس واضح | بطاقة إرسال الميكروفون | إرسال |
| RX/Download | سهم رأسي لأسفل | بطاقة استقبال ReaStream | استقبال |
| APO waveform | أعمدة صوتية رأسية متفاوتة | بطاقة مرور الصوت | نشاط المعالجة |
| Signal quality | أربعة أعمدة متزايدة | بطاقة جودة الاتصال | جودة الاتصال |
| Check | علامة صح داخل دائرة/قرص | نجاح التحقق أو APO | نجاح مؤكد فقط |
| Pause | خطان رأسيان سميكان | زر Bypass عند تشغيل المعالجة | إيقاف المعالجة |
| Play | مثلث تشغيل واضح | زر Bypass عند إيقاف المعالجة | تشغيل المعالجة |
| Info | دائرة زرقاء بحرف/نقطة i واضحة | مساعدة Bypass | معلومة مساعدة |
| Refresh | سهم دائري بسهم رأس واضح | أسفل صفحة الأجهزة يسارًا | تحديث القائمة |
| Minimize | شرطة أفقية دقيقة | شريط العنوان يمينًا | تصغير |
| Close | خطان قطريان رفيعان X | شريط العنوان أقصى اليمين | إغلاق |

**قيود الأيقونات:**
- لا تستبدل ECG بأيقونة موجة عشوائية أو ترس بأيقونة إعدادات مختلفة بصريًا.
- لا تستخدم دائرة Radio بدل Checkbox.
- يجب أن تكون الأيقونات داخل حدودها مع هوامش متساوية ومحاذاة بصرية، لا مجرد محاذاة حسابية.
- حافظ على حجم أيقونة الشعار في شريط العنوان أكبر قليلًا من أيقونات التبويبات.
- الأيقونات النشطة لها لون accent واضح؛ غير النشطة muted.
- لا تجعل أيقونة النجاح خضراء إلا عند تحقق الشروط الوظيفية.

## A10. الحالات التفاعلية التي يجب تمثيلها بصريًا

لكل عنصر، لا بد من تحديد الشكل في الحالات التالية دون تغيير هندسته الأساسية:
- Normal / Idle.
- Hover: زيادة خفيفة في السطوع/التوهج فقط.
- Pressed: انخفاض/تغير سطوع طفيف، دون قفزة في الحجم.
- Active/Selected: تدرج/إطار/توهج مطابق للون الدلالي.
- Disabled: لون muted مع وضوح كافٍ، ولا يبدو كأنه نشط.
- Success: أخضر مع Check عند تحقق حقيقي.
- Warning/Error: Amber/Red فقط عند وجود سبب حقيقي، لا تستخدمهما لحالة عدم الاختيار المحايدة.
- Loading/Refreshing: مؤشر مفهوم لا يغيّر توزيع العناصر أو يضيف بطاقة جديدة.

### قواعد الحالة
- عدم اختيار ميكروفون: حالة محايدة وتعليمات، لا تحذير قديم ولا بيانات endpoint سابقة.
- اختيار جهاز فقط: لا يعني أن APO مطبق.
- Apply ناجح: لا يكفي وحده لعرض حالة نشطة دائمة؛ يلزم تحقق runtime حديث.
- Check الأخضر في بطاقة APO يتطلب object/config، وLockForProcess، وملاحظة endpoint في APOProcess، وعدم كون الحالة DISABLED.
- الموجة وPROCESSING يتطلبان TX وRX حديثين وصالحين لنفس endpoint.
- Global Bypass يعكس الحالة العامة الفعلية والمحفوظة، لا حالة UI محلية مؤقتة.

## A11. تخطيط مرن مع الحفاظ على النسب

- اعتبر حدود النافذة هي مرجع الإحداثيات، لا شاشة المستخدم ولا أبعاد ملف الصورة الخام.
- استخدم نسب العرض والارتفاع/Anchor أو layout functions القائمة حاليًا حيث تسمح، مع الاحتفاظ بالبنية الحالية.
- لا تُحوّل WinForms إلى بنية جديدة أو TableLayoutPanel لمجرد محاكاة CSS.
- حافظ على الهوامش الأفقية متقاربة على جانبي البطاقة.
- حافظ على فجوات موحدة داخل كل مجموعة بطاقات.
- في صفحة الحالة، يجب أن تتسع العناصر كلها رأسيًا داخل النافذة الاعتيادية دون Scroll.
- إذا قل عرض النافذة قليلًا، تتقلص المسافات الأفقية بشكل متوازن مع بقاء النصوص والأيقونات مقروءة؛ لا تُقص البطاقة أو تُخفي Bypass.
- لا تعالج ضيق العرض بتغيير ترتيب العناصر أو دمج البطاقات.
- لا يُسمح بظهور تداخل عند DPI scaling أو اختلاف مساحة العمل.
- النافذة المرجعية في صورة المستخدم تقارب 728×972؛ نافذة المستخدم الفعلية قد تقارب 690×970، ولذلك يجب أن يكون تخطيط التنفيذ مرنًا أفقيًا مع المحافظة على الارتفاع وتوزيع المساحة.

## A12. مطابقة عناصر التنفيذ والاختبار

قبل تعديل أي عنصر:
1. حدّد اسم العنصر الحالي في المصدر.
2. اربطه بالقسم المقابل أعلاه.
3. قارن مكانه وحجمه ولونه وخطه وأيقونته وحالته.
4. سجّل الفرق المحدد، لا وصفًا عامًا مثل «التصميم غير مطابق».
5. عدّل عنصرًا/مجموعة مترابطة واحدة في كل خطوة.
6. حدّث اختبار UI contract ليختبر invariant بصريًا/هيكليًا دون إضعاف الاختبارات.
7. نفّذ GitHub Actions وانتظر نجاح البناء قبل أي تعديل تالٍ.
8. لا تعتبر نجاح CI إثباتًا للمطابقة البصرية؛ يلزم فحص لقطة شاشة من النسخة المثبتة على Windows.
9. احتفظ بهذه المواصفة مرجعًا دائمًا؛ لا تطلب من المستخدم إعادة رفع الصورة لتذكّر ما فيها.
10. إذا تعارضت معلومة تنفيذية قديمة مع هذا الملحق أو مع استثناءات المستخدم، تُقدّم المواصفة الأحدث.

### قائمة التحقق البصرية النهائية
- [ ] نافذة واحدة موحدة، بإطار Navy مستدير وتوهج أزرق رفيع.
- [ ] شعار ECG، اسم البرنامج، ورقم الإصدار في سطر العنوان.
- [ ] تصغير وإغلاق فقط؛ لا Maximize.
- [ ] كبسولة تبويبات واحدة، active blue gradient/glow، inactive dark.
- [ ] التسميات: «اختيار الأجهزة» و«الحالة».
- [ ] صفحة الحالة بنفس ترتيب البطاقات: حالة المعالجة، بطاقة APO، 4 قياسات، Bypass.
- [ ] لا توجد بطاقة «مراقبة الاتصال في الوقت الفعلي» أو بطاقة زائدة.
- [ ] بطاقة الحالة العليا داكنة خضراء/تركوازية، ميكروفون بحلقات، نص، شارة اتصال وموجة.
- [ ] بطاقة APO أفقية بأيقونة سماعة واسم endpoint وعلامة تحقق مشروطة.
- [ ] القياسات أربع بطاقات 2×2 مع أيقونات TX/RX/APO/Signal الصحيحة.
- [ ] Bypass بطاقة مستقلة في أسفل الصفحة، ظاهرة بالكامل، بزر كبسولي متدرج ومساعدة أسفله.
- [ ] صفحة الأجهزة: بطاقة تعليمات، شريط عدد الأجهزة، صفوف أجهزة، تحقق، Apply، Refresh.
- [ ] صف الجهاز المحدد أخضر/تركوازي بإطار وتوهج وشارة «محدد».
- [ ] مربعات Checkbox مربعة، لا دوائر Radio.
- [ ] التمرير داخل قائمة الأجهزة فقط، لا تمرير صفحة الحالة.
- [ ] لا قص للنصوص أو الأيقونات أو البطاقات، ولا تداخل RTL/LTR.
- [ ] ألوان التدرج والتوهج والخطوط والزوايا والمسافات متناسقة مع المرجع.
- [ ] حالات Hover/Pressed/Disabled/Success/Warning لا تغيّر التخطيط.
- [ ] جميع الحالات البصرية تعكس بيانات runtime الحقيقية ولا تزيّف حالة APO.
- [ ] لا يتغير سلوك الأجهزة أو APO أو Global Bypass بسبب التعديلات البصرية.


## مرجع الصورة الأصلية والقصاصات الدقيقة

الصورة الأصلية محفوظة في [`clean/MicBridge APO NEW UI.png`](../MicBridge%20APO%20NEW%20UI.png) وهي المرجع البصري الفعلي، وليست مجرد مثال. خريطة القصاصات والإحداثيات الرقمية لكل أيقونة وبطاقة موجودة في [`UI_VISUAL_REFERENCE_MAP.json`](UI_VISUAL_REFERENCE_MAP.json). عند مطابقة أيقونة، يجب قص مستطيلها المحدد من الصورة الأصلية ومقارنة البكسلات/الشكل الناتج؛ لا تختَر أيقونة عامة اعتمادًا على اسمها أو وصفها. الاستثناءات الثلاثة للمستخدم مسجلة داخل الخريطة.
