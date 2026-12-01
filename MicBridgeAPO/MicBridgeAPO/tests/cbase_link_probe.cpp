#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <audioenginebaseapo.h>
#include <baseaudioprocessingobject.h>

// This probe deliberately exercises construction and destruction so the
// linker must resolve the CBaseAudioProcessingObject implementation.
static APO_REG_PROPERTIES g_registrationProperties{};

class CBaseLinkProbe final : public CBaseAudioProcessingObject {
public:
    CBaseLinkProbe() : CBaseAudioProcessingObject(&g_registrationProperties) {}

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
