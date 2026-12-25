# MicBridgeAPO — WebView2 UI experiment

This isolated experiment hosts the existing visual prototype in a borderless Windows Forms window using Microsoft Edge WebView2.

## Scope and safety boundary

- This project is separate from the production application.
- It does not reference, compile, load, or call the APO, Blender, or ReaStream components.
- The prototype's HTML, CSS, and existing JavaScript are copied from `rebuild/clean-architecture-20261215`.
- JavaScript remains a visual prototype only. Its preview controls do not represent live Windows or APO state. Preview selectors are hidden during normal use; append `?preview=1` to the local `index.html` URL to show them for visual-state testing.
- The only added JavaScript bridge messages are window actions: minimize, close, and begin dragging the title bar.
- The test window opens at 750 × 880 client pixels, can be resized while preserving the 750:880 aspect ratio, and scales its rounded corners with the window.
- WebView2 user data is placed beside the extracted test executable for this experiment. It does not use LocalAppData. A production implementation must use an installer-provisioned ProgramData directory with appropriate ACLs.

## Build

GitHub Actions builds this project on Windows Server 2022 using .NET Framework 4.8 targeting support and restores the pinned WebView2 NuGet SDK.

The artifact contains the test executable and its WebView assets. The target PC must have the Microsoft Edge WebView2 Evergreen Runtime installed. The build does not install that runtime.

## Run

1. Download and extract the `WebView2-Prototype-Windows-x64` artifact.
2. Run `MicBridge.WebView2Prototype.exe`.
3. If WebView2 Runtime is missing, install the Microsoft Edge WebView2 Evergreen Runtime and launch again.

This is a visual/hosting proof of concept, not a production installer or a replacement for the current MicBridgeAPO UI.
