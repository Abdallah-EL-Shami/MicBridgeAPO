#include <windows.h>
#include <audioenginebaseapo.h>
#include <baseaudioprocessingobject.h>

// This probe deliberately exercises construction and destruction so the
// linker must resolve the CBaseAudioProcessingObject implementation.
static APO_REG_PROPERTIES g_registrationProperties{};

class CBaseLinkProbe final : public CBaseAudioProcessingObject {
public:
    CBaseLinkProbe() : CBaseAudioProcessingObject(&g_registrationProperties) {}

    STDMETHOD(QueryInterface)(REFIID, void** value) override {
        if (!value) return E_POINTER;
        *value = nullptr;
        return E_NOINTERFACE;
    }
    STDMETHOD_(ULONG, AddRef)() override { return 1; }
    STDMETHOD_(ULONG, Release)() override { return 1; }

    STDMETHOD_(void, APOProcess)(
        UINT32,
        APO_CONNECTION_PROPERTY**,
        UINT32,
        APO_CONNECTION_PROPERTY**) override
    {
    }
};

int main() {
    CBaseLinkProbe probe;
    return 0;
}
