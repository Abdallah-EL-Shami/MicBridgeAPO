#pragma once

#ifdef _WIN32
#include <string>

namespace micbridge::diagnostics {

// Initializes the shared ProgramData backend log under MicBridgeAPO\\Logs.
// Logging uses the shared ProgramData location exclusively.
void InitializeDiagnosticLog() noexcept;
void WriteDiagnosticLog(const wchar_t* component,
                        const wchar_t* stage,
                        const wchar_t* outcome,
                        const std::wstring& detail = L"") noexcept;

} // namespace micbridge::diagnostics
#endif
