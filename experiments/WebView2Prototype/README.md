# MicBridgeAPO — WebView2 UI experiment

This isolated Windows Forms host displays the approved MicBridgeAPO visual prototype inside Microsoft Edge WebView2.

## Scope and safety boundary

- This project remains separate from the production application.
- It does not reference, compile, load, or call the APO, Blender, ReaStream, or Windows device-control services.
- `Web/index.html`, `Web/styles.css`, and `Web/app.js` are copied from `design-prototype/` without redesign or behavioral changes. The HTML adds only the existing `webview-host.js` bridge script required for native window controls.
- The prototype remains visual-only. Device names and state transitions are sample UI data; they are not live Windows device/APO state.
- Preview selectors are hidden in normal launch. Use `MicBridge.WebView2Prototype.exe --preview` to show the visual-state test controls. This is equivalent to opening the page with `?preview=1`.
- The only native bridge messages are window actions: minimize, close, and begin dragging the title bar. No device or APO command is exposed.
- The test window opens at 750 × 880 client pixels, can be resized while preserving the 750:880 aspect ratio, and scales its rounded corners with the window.
- WebView2 user data is placed beside the extracted test executable for this experiment. It does not use LocalAppData. A production implementation must use an installer-provisioned ProgramData directory with appropriate ACLs.

## Build

GitHub Actions builds this project on Windows Server 2022 using .NET Framework 4.8 targeting support and restores the pinned WebView2 NuGet SDK.

The `Web` folder is copied beside the executable in the build output. The target PC must have the Microsoft Edge WebView2 Evergreen Runtime installed; the build does not install that runtime.

## Run on Windows

1. Download and extract the `WebView2-Prototype-Windows-x64` artifact.
2. Run `MicBridge.WebView2Prototype.exe` for the normal UI view.
3. Run `MicBridge.WebView2Prototype.exe --preview` to expose the visual-state selectors for testing.
4. If WebView2 Runtime is missing, install the Microsoft Edge WebView2 Evergreen Runtime and launch again.

This is a visual/hosting proof of concept, not a production installer or a replacement for the current MicBridgeAPO UI.
