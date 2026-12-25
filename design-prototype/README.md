# MicBridgeAPO UI prototype

This folder contains a standalone browser mockup of the current MicBridgeAPO desktop UI direction.

## Open it

Open `index.html` in a modern browser. No build step or server is required. The font is loaded from Google Fonts when internet access is available; system fallbacks are included.

## Included interactions

- Both Arabic capsule tabs are real buttons. Clicking switches between the device-selection and status panels.
- Keyboard navigation is supported with Left/Right arrows, Home, and End while a tab has focus.
- Selecting an available microphone reveals the Apply button; clearing the selection hides it.
- The global bypass switches are interactive and stay synchronized between panels.
- Refresh and Apply provide visual-only feedback.

## Important boundary

This is a visual/interaction prototype only. Device names and status values are illustrative. It does not enumerate Windows recording devices, attach/detach the APO, modify Windows audio settings, or call MicBridgeAPO binaries. It is separate from the PowerShell/Windows Forms application and does not change its runtime architecture.

The reference application target is approximately 690 px wide by 970 px high. The prototype uses a responsive browser frame to make the layout reviewable at desktop and smaller widths.
