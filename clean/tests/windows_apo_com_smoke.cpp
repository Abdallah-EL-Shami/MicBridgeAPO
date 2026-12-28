#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <objbase.h>
#include <audioenginebaseapo.h>
#include <audiomediatype.h>
#include "../src/apo/audio_sample_converter.h"

#include <atomic>
#include <cstdio>
#include <cstring>
#include <cstdint>

static const CLSID CLSID_MicBridgeAPO =
    {0xA3F6C1D2, 0x7B84, 0x4E19, {0x9C, 0x55, 0x2D, 0x8E, 0x1F, 0x0B, 0x6A, 0x47}};

using DllGetClassObjectFn = HRESULT (STDAPICALLTYPE*)(REFCLSID, REFIID, LPVOID*);

// Minimal controlling unknown used to exercise COM aggregation. The outer
// exposes IUnknown itself and delegates all other interfaces to the inner.
class TestOuter final : public IUnknown {
public:
    IUnknown* inner = nullptr;
    ULONG refs = 1;

    STDMETHOD(QueryInterface)(REFIID iid, void** ppv) override {
        if (!ppv) return E_POINTER;
        *ppv = nullptr;
        if (iid == IID_IUnknown) {
            *ppv = static_cast<IUnknown*>(this);
            AddRef();
            return S_OK;
        }
        return inner ? inner->QueryInterface(iid, ppv) : E_NOINTERFACE;
    }
    STDMETHOD_(ULONG, AddRef)() override { return ++refs; }
    STDMETHOD_(ULONG, Release)() override {
        const ULONG remaining = --refs;
        if (remaining == 0 && inner) {
            IUnknown* owned = inner;
            inner = nullptr;
            owned->Release();
        }
        return remaining;
    }
};


class TestAudioMediaType final : public IAudioMediaType {
public:
    explicit TestAudioMediaType(WORD bits, WORD tag = WAVE_FORMAT_IEEE_FLOAT,
                                WORD channels = 1, DWORD rate = 48000) {
        format_.wFormatTag = tag;
        format_.nChannels = channels;
        format_.nSamplesPerSec = rate;
        format_.wBitsPerSample = bits;
        format_.nBlockAlign = static_cast<WORD>(channels * (bits / 8));
        format_.nAvgBytesPerSec = rate * format_.nBlockAlign;
        format_.cbSize = 0;
    }

    TestAudioMediaType(WORD channels, DWORD rate, DWORD channelMask,
                       WORD validBits, const GUID& subFormat) {
        extensible_.Format.wFormatTag = WAVE_FORMAT_EXTENSIBLE;
        extensible_.Format.nChannels = channels;
        extensible_.Format.nSamplesPerSec = rate;
        extensible_.Format.wBitsPerSample = 32;
        extensible_.Format.nBlockAlign = static_cast<WORD>(channels * sizeof(float));
        extensible_.Format.nAvgBytesPerSec = rate * extensible_.Format.nBlockAlign;
        extensible_.Format.cbSize = 22;
        extensible_.Samples.wValidBitsPerSample = validBits;
        extensible_.dwChannelMask = channelMask;
        extensible_.SubFormat = subFormat;
        useExtensible_ = true;
    }

    STDMETHOD(QueryInterface)(REFIID iid, void** ppv) override {
        if (!ppv) return E_POINTER;
        *ppv = nullptr;
        if (iid == IID_IUnknown || iid == __uuidof(IAudioMediaType)) {
            *ppv = static_cast<IAudioMediaType*>(this);
            AddRef();
            return S_OK;
        }
        return E_NOINTERFACE;
    }
    STDMETHOD_(ULONG, AddRef)() override { return ++refs_; }
    STDMETHOD_(ULONG, Release)() override {
        const ULONG remaining = --refs_;
        if (!remaining) delete this;
        return remaining;
    }
    const WAVEFORMATEX* STDMETHODCALLTYPE GetAudioFormat() override {
        return useExtensible_ ? &extensible_.Format : &format_;
    }
    STDMETHOD(GetUncompressedAudioFormat)(UNCOMPRESSEDAUDIOFORMAT* value) override {
        if (!value) return E_POINTER;
        ZeroMemory(value, sizeof(*value));
        const WAVEFORMATEX* wave = GetAudioFormat();
        if (!wave || wave->nChannels == 0 || wave->nSamplesPerSec == 0 ||
            wave->wBitsPerSample == 0 || (wave->wBitsPerSample % 8) != 0) {
            return E_INVALIDARG;
        }

        static const GUID kPcm =
            {0x00000001, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71}};
        static const GUID kFloat =
            {0x00000003, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71}};

        value->dwSamplesPerFrame = wave->nChannels;
        value->dwBytesPerSampleContainer = wave->wBitsPerSample / 8;
        value->dwValidBitsPerSample = wave->wBitsPerSample;
        value->fFramesPerSecond = static_cast<FLOAT>(wave->nSamplesPerSec);
        if (wave->wFormatTag == WAVE_FORMAT_EXTENSIBLE) {
            if (wave->cbSize < 22) return E_INVALIDARG;
            const auto* extensible = reinterpret_cast<const WAVEFORMATEXTENSIBLE*>(wave);
            value->guidFormatType = extensible->SubFormat;
            value->dwValidBitsPerSample = extensible->Samples.wValidBitsPerSample;
            value->dwChannelMask = extensible->dwChannelMask;
        } else if (wave->wFormatTag == WAVE_FORMAT_PCM) {
            value->guidFormatType = kPcm;
        } else if (wave->wFormatTag == WAVE_FORMAT_IEEE_FLOAT) {
            value->guidFormatType = kFloat;
        } else {
            return E_INVALIDARG;
        }
        return S_OK;
    }
    STDMETHOD(IsCompressedFormat)(BOOL* value) override {
        if (!value) return E_POINTER;
        *value = FALSE;
        return S_OK;
    }
    STDMETHOD(IsEqual)(IAudioMediaType* other, DWORD* flags) override {
        if (!flags) return E_POINTER;
        *flags = 0;
        return other == this ? S_OK : S_FALSE;
    }

private:
    std::atomic<ULONG> refs_{1};
    WAVEFORMATEX format_{};
    WAVEFORMATEXTENSIBLE extensible_{};
    bool useExtensible_ = false;
};

#define CHECK_HR(expr) do { HRESULT _hr=(expr); if (FAILED(_hr)) { std::printf("FAIL line %d: %s -> 0x%08X\\n", __LINE__, #expr, (unsigned)_hr); return 1; } } while (0)
#define CHECK_TRUE(expr) do { if (!(expr)) { std::printf("FAIL line %d: %s\\n", __LINE__, #expr); return 1; } } while (0)

static bool RunConverterTests() {
    using namespace mb_audio;
    Format f16{};
    WAVEFORMATEX w16{};
    w16.wFormatTag=WAVE_FORMAT_PCM; w16.nChannels=1; w16.nSamplesPerSec=48000;
    w16.wBitsPerSample=16; w16.nBlockAlign=2; w16.nAvgBytesPerSec=96000;
    if (!Describe(&w16,f16)) return false;
    const uint8_t raw16[]={0x00,0x80,0xff,0x7f,0x00,0x00};
    float samples16[3]{};
    uint8_t round16[sizeof(raw16)]{};
    if (!Decode(raw16,samples16,3,f16) || samples16[0]!=-1.0f ||
        samples16[1]<0.9999f || samples16[2]!=0.0f ||
        !Encode(samples16,round16,3,f16) ||
        std::memcmp(raw16,round16,sizeof(raw16))!=0) return false;

    Format f24{};
    WAVEFORMATEX w24{};
    w24.wFormatTag=WAVE_FORMAT_PCM; w24.nChannels=1; w24.nSamplesPerSec=48000;
    w24.wBitsPerSample=24; w24.nBlockAlign=3; w24.nAvgBytesPerSec=144000;
    if (!Describe(&w24,f24)) return false;
    const uint8_t raw24[]={0x00,0x00,0x80,0xff,0xff,0x7f};
    float samples24[2]{};
    uint8_t round24[sizeof(raw24)]{};
    if (!Decode(raw24,samples24,2,f24) || samples24[0]!=-1.0f ||
        samples24[1]<0.99999f || !Encode(samples24,round24,2,f24) ||
        std::memcmp(raw24,round24,sizeof(raw24))!=0) return false;

    Format f32{};
    WAVEFORMATEX w32{};
    w32.wFormatTag=WAVE_FORMAT_PCM; w32.nChannels=1; w32.nSamplesPerSec=48000;
    w32.wBitsPerSample=32; w32.nBlockAlign=4; w32.nAvgBytesPerSec=192000;
    if (!Describe(&w32,f32)) return false;
    const uint8_t raw32[]={0x00,0x00,0x00,0x80,0xff,0xff,0xff,0x7f};
    float samples32[2]{};
    uint8_t round32[sizeof(raw32)]{};
    if (!Decode(raw32,samples32,2,f32) || samples32[0]!=-1.0f ||
        samples32[1]<0.999999f || !Encode(samples32,round32,2,f32) ||
        std::memcmp(raw32,round32,sizeof(raw32))!=0) return false;

    WAVEFORMATEXTENSIBLE w24in32{};
    w24in32.Format.wFormatTag=WAVE_FORMAT_EXTENSIBLE;
    w24in32.Format.nChannels=1; w24in32.Format.nSamplesPerSec=48000;
    w24in32.Format.wBitsPerSample=32; w24in32.Format.nBlockAlign=4;
    w24in32.Format.nAvgBytesPerSec=192000; w24in32.Format.cbSize=22;
    w24in32.Samples.wValidBitsPerSample=24;
    w24in32.SubFormat=GUID{0x00000001,0x0000,0x0010,{0x80,0x00,0x00,0xaa,0x00,0x38,0x9b,0x71}};
    Format f24in32{};
    const uint8_t raw24in32[]={0x00,0x00,0x00,0x80,0x00,0xff,0xff,0x7f};
    float samples24in32[2]{};
    uint8_t round24in32[sizeof(raw24in32)]{};
    if (!Describe(&w24in32.Format,f24in32) ||
        !Decode(raw24in32,samples24in32,2,f24in32) ||
        samples24in32[0]!=-1.0f || samples24in32[1]<0.99999f ||
        !Encode(samples24in32,round24in32,2,f24in32) ||
        std::memcmp(raw24in32,round24in32,sizeof(raw24in32))!=0) return false;

    Format ff{};
    WAVEFORMATEX wf{};
    wf.wFormatTag=WAVE_FORMAT_IEEE_FLOAT; wf.nChannels=1; wf.nSamplesPerSec=48000;
    wf.wBitsPerSample=32; wf.nBlockAlign=4; wf.nAvgBytesPerSec=192000;
    if (!Describe(&wf,ff)) return false;
    const float floatInput[]={-0.75f,0.0f,0.625f};
    uint8_t floatBytes[sizeof(floatInput)]{};
    float floatOutput[3]{};
    if (!Encode(floatInput,floatBytes,3,ff) ||
        !Decode(floatBytes,floatOutput,3,ff) ||
        std::memcmp(floatInput,floatOutput,sizeof(floatInput))!=0) return false;

    // Explicit mono format matrix: converter acceptance must preserve each
    // requested rate and bit depth. The lifecycle matrix below separately
    // verifies that APO negotiation and LockForProcess preserve those rates.
    const DWORD rates[] = {44100, 48000, 96000};
    const WORD depths[] = {16, 24};
    for (WORD depth : depths) {
        for (DWORD rate : rates) {
            WAVEFORMATEX matrix{};
            matrix.wFormatTag = WAVE_FORMAT_PCM;
            matrix.nChannels = 1;
            matrix.nSamplesPerSec = rate;
            matrix.wBitsPerSample = depth;
            matrix.nBlockAlign = static_cast<WORD>(depth / 8);
            matrix.nAvgBytesPerSec = rate * matrix.nBlockAlign;
            Format matrixFormat{};
            if (!Describe(&matrix, matrixFormat) ||
                matrixFormat.sampleRate != rate ||
                matrixFormat.channels != 1 ||
                matrixFormat.containerBits != depth ||
                matrixFormat.validBits != depth ||
                matrixFormat.blockAlign != matrix.nBlockAlign ||
                matrixFormat.avgBytesPerSec != matrix.nAvgBytesPerSec) return false;

            const uint8_t source[] = {
                0x00, 0x00, 0x00, 0x80, 0xff, 0x7f, 0x35, 0x12
            };
            float decoded[2]{};
            uint8_t encoded[sizeof(source)]{};
            const uint32_t bytesPerSample = depth / 8;
            if (!Decode(source, decoded, 2, matrixFormat) ||
                !Encode(decoded, encoded, 2, matrixFormat) ||
                std::memcmp(source, encoded, 2 * bytesPerSample) != 0) return false;
        }
    }

    WAVEFORMATEX malformed=w16;
    malformed.nBlockAlign=0;
    Format ignored{};
    if (Describe(&malformed,ignored)) return false;
    return true;
}

int wmain(int argc, wchar_t** argv) {
    if (argc != 2) {
        wprintf(L"Usage: apo_com_smoke.exe <path-to-MicBridgeAPO.dll>\\n");
        return 2;
    }

    HMODULE module = LoadLibraryW(argv[1]);
    CHECK_TRUE(module != nullptr);
    auto getClassObject = reinterpret_cast<DllGetClassObjectFn>(
        GetProcAddress(module, "DllGetClassObject"));
    CHECK_TRUE(getClassObject != nullptr);

    CHECK_HR(CoInitializeEx(nullptr, COINIT_MULTITHREADED));
    CHECK_TRUE(RunConverterTests());

    using DllCanUnloadNowFn = HRESULT (STDAPICALLTYPE*)();
    auto canUnload = reinterpret_cast<DllCanUnloadNowFn>(GetProcAddress(module, "DllCanUnloadNow"));
    CHECK_TRUE(canUnload != nullptr);

    IClassFactory* factory = nullptr;
    CHECK_HR(getClassObject(CLSID_MicBridgeAPO, IID_IClassFactory,
                            reinterpret_cast<void**>(&factory)));
    CHECK_TRUE(canUnload() == S_FALSE);

    // Factory references must keep the DLL non-unloadable and balance exactly.
    IUnknown* factoryIdentity = nullptr;
    CHECK_HR(factory->QueryInterface(IID_IUnknown, reinterpret_cast<void**>(&factoryIdentity)));
    CHECK_TRUE(canUnload() == S_FALSE);
    factoryIdentity->Release();

    factory->AddRef();
    CHECK_TRUE(canUnload() == S_FALSE);
    factory->Release();

    IAudioProcessingObject* apo = nullptr;
    CHECK_HR(factory->CreateInstance(nullptr, __uuidof(IAudioProcessingObject),
                                     reinterpret_cast<void**>(&apo)));

    APO_REG_PROPERTIES* props = nullptr;
    CHECK_HR(apo->GetRegistrationProperties(&props));
    CHECK_TRUE(props != nullptr);
    CHECK_TRUE(IsEqualCLSID(props->clsid, CLSID_MicBridgeAPO));
    CHECK_TRUE(props->Flags == (APO_FLAG)(APO_FLAG_DEFAULT | APO_FLAG_INPLACE));
    CHECK_TRUE(props->u32MinInputConnections == 1 && props->u32MaxInputConnections == 1);
    CHECK_TRUE(props->u32MinOutputConnections == 1 && props->u32MaxOutputConnections == 1);
    CHECK_TRUE(props->u32NumAPOInterfaces == 1);
    CHECK_TRUE(IsEqualIID(props->iidAPOInterfaceList[0], __uuidof(IAudioProcessingObject)));
    CoTaskMemFree(props);

    IAudioProcessingObjectRT* rt = nullptr;
    IAudioProcessingObjectConfiguration* config = nullptr;
    IAudioSystemEffects* effects = nullptr;
    IAudioSystemEffects2* effects2 = nullptr;
    CHECK_HR(apo->QueryInterface(__uuidof(IAudioProcessingObjectRT), reinterpret_cast<void**>(&rt)));
    CHECK_HR(apo->QueryInterface(__uuidof(IAudioProcessingObjectConfiguration), reinterpret_cast<void**>(&config)));
    CHECK_HR(apo->QueryInterface(__uuidof(IAudioSystemEffects), reinterpret_cast<void**>(&effects)));
    CHECK_HR(apo->QueryInterface(__uuidof(IAudioSystemEffects2), reinterpret_cast<void**>(&effects2)));
    LPGUID effectIds = reinterpret_cast<LPGUID>(static_cast<ULONG_PTR>(1));
    UINT effectCount = 99;
    CHECK_HR(effects2->GetEffectsList(&effectIds, &effectCount, nullptr));
    CHECK_TRUE(effectIds == nullptr && effectCount == 0);

    CHECK_HR(apo->Initialize(0, nullptr));
    HRESULT secondInit = apo->Initialize(0, nullptr);
    CHECK_TRUE(secondInit == APOERR_ALREADY_INITIALIZED);

    effects2->Release();
    effects->Release();
    config->Release();
    rt->Release();
    apo->Release();

    // Aggregation is accepted only when the factory is asked for the inner
    // IUnknown. All public APO interfaces must share the outer identity.
    TestOuter outer;
    IAudioProcessingObject* invalidAggregated = nullptr;
    HRESULT invalidAggregation = factory->CreateInstance(
        &outer, __uuidof(IAudioProcessingObject),
        reinterpret_cast<void**>(&invalidAggregated));
    CHECK_TRUE(invalidAggregation == CLASS_E_NOAGGREGATION);
    CHECK_TRUE(invalidAggregated == nullptr);

    IUnknown* innerUnknown = nullptr;
    CHECK_HR(factory->CreateInstance(&outer, IID_IUnknown,
                                     reinterpret_cast<void**>(&innerUnknown)));
    CHECK_TRUE(innerUnknown != nullptr);
    outer.inner = innerUnknown;
    CHECK_TRUE(canUnload() == S_FALSE);

    IAudioProcessingObject* aggregatedApo = nullptr;
    CHECK_HR(outer.QueryInterface(__uuidof(IAudioProcessingObject),
                                  reinterpret_cast<void**>(&aggregatedApo)));
    IUnknown* aggregatedIdentity = nullptr;
    CHECK_HR(aggregatedApo->QueryInterface(IID_IUnknown,
                                           reinterpret_cast<void**>(&aggregatedIdentity)));
    CHECK_TRUE(aggregatedIdentity == static_cast<IUnknown*>(&outer));
    aggregatedIdentity->Release();
    IAudioSystemEffects2* aggregatedEffects2 = nullptr;
    CHECK_HR(aggregatedApo->QueryInterface(__uuidof(IAudioSystemEffects2), reinterpret_cast<void**>(&aggregatedEffects2)));
    effectIds = reinterpret_cast<LPGUID>(static_cast<ULONG_PTR>(1));
    effectCount = 99;
    CHECK_HR(aggregatedEffects2->GetEffectsList(&effectIds, &effectCount, nullptr));
    CHECK_TRUE(effectIds == nullptr && effectCount == 0);
    aggregatedEffects2->Release();
    CHECK_HR(aggregatedApo->Initialize(0, nullptr));
    aggregatedApo->Release();
    CHECK_TRUE(outer.refs == 1);
    outer.Release();
    CHECK_TRUE(outer.inner == nullptr);
    CHECK_TRUE(canUnload() == S_FALSE);

    // A fresh object must reject a malformed initialization header.
    IAudioProcessingObject* invalidApo = nullptr;
    CHECK_HR(factory->CreateInstance(nullptr, __uuidof(IAudioProcessingObject),
                                     reinterpret_cast<void**>(&invalidApo)));
    APOInitBaseStruct bad{};
    bad.cbSize = sizeof(bad);
    bad.clsid = CLSID_NULL;
    HRESULT badHr = invalidApo->Initialize(sizeof(bad), reinterpret_cast<BYTE*>(&bad));
    CHECK_TRUE(badHr == E_INVALIDARG);
    invalidApo->Release();

    // A correctly formed Windows system-effects v1 payload is accepted and
    // is the only kind of non-empty initialization payload that may start
    // the streaming bridge (v2 is also recognized, subject to discoveryOnly).
    APOInitSystemEffects good{};
    good.APOInit.cbSize = sizeof(good);
    good.APOInit.clsid = CLSID_MicBridgeAPO;
    IAudioProcessingObject* validApo = nullptr;
    CHECK_HR(factory->CreateInstance(nullptr, __uuidof(IAudioProcessingObject),
                                     reinterpret_cast<void**>(&validApo)));
    CHECK_HR(validApo->Initialize(sizeof(good), reinterpret_cast<BYTE*>(&good)));

    // Exercise the documented Windows system-effects initialization payloads.
    // A null device collection is logged but remains non-fatal in this first
    // diagnostic pass; live Audio Engine tests will verify real endpoint data.
    APOInitSystemEffects systemEffectsV1{};
    systemEffectsV1.APOInit.cbSize = sizeof(systemEffectsV1);
    systemEffectsV1.APOInit.clsid = CLSID_MicBridgeAPO;
    IAudioProcessingObject* v1Apo = nullptr;
    CHECK_HR(factory->CreateInstance(nullptr, __uuidof(IAudioProcessingObject),
                                     reinterpret_cast<void**>(&v1Apo)));
    CHECK_HR(v1Apo->Initialize(sizeof(systemEffectsV1),
                               reinterpret_cast<BYTE*>(&systemEffectsV1)));
    v1Apo->Release();

    APOInitSystemEffects2 systemEffectsV2{};
    systemEffectsV2.APOInit.cbSize = sizeof(systemEffectsV2);
    systemEffectsV2.APOInit.clsid = CLSID_MicBridgeAPO;
    systemEffectsV2.AudioProcessingMode = GUID_NULL;
    systemEffectsV2.InitializeForDiscoveryOnly = TRUE;
    IAudioProcessingObject* v2Apo = nullptr;
    CHECK_HR(factory->CreateInstance(nullptr, __uuidof(IAudioProcessingObject),
                                     reinterpret_cast<void**>(&v2Apo)));
    CHECK_HR(v2Apo->Initialize(sizeof(systemEffectsV2),
                               reinterpret_cast<BYTE*>(&systemEffectsV2)));
    v2Apo->Release();

    // Unknown larger payloads must not be miscast as APOInitSystemEffects2.
    struct ExtendedInitPayload {
        APOInitBaseStruct base;
        BYTE extension[sizeof(APOInitSystemEffects2)];
    } extendedPayload{};
    extendedPayload.base.cbSize = sizeof(extendedPayload);
    extendedPayload.base.clsid = CLSID_MicBridgeAPO;
    IAudioProcessingObject* extendedApo = nullptr;
    CHECK_HR(factory->CreateInstance(nullptr, __uuidof(IAudioProcessingObject),
                                     reinterpret_cast<void**>(&extendedApo)));
    CHECK_HR(extendedApo->Initialize(sizeof(extendedPayload),
                                     reinterpret_cast<BYTE*>(&extendedPayload)));
    extendedApo->Release();

    // Exercise format negotiation with concrete WAVEFORMATEX descriptors.
    // The media type objects are test doubles; this validates the APO contract,
    // not the Windows Audio Engine's own media-type implementation.
    auto* floatType = new TestAudioMediaType(32);
    auto* pcmType = new TestAudioMediaType(16, WAVE_FORMAT_PCM);
    IAudioMediaType* supported = nullptr;
    CHECK_HR(validApo->IsInputFormatSupported(nullptr, floatType, &supported));
    CHECK_TRUE(supported == floatType);
    supported->Release();
    supported = nullptr;
    CHECK_HR(validApo->IsOutputFormatSupported(floatType, floatType, &supported));
    CHECK_TRUE(supported == floatType);
    supported->Release();
    supported = nullptr;
    CHECK_HR(validApo->IsInputFormatSupported(nullptr, pcmType, &supported));
    CHECK_TRUE(supported == pcmType);
    supported->Release();
    supported = nullptr;
    CHECK_HR(validApo->IsOutputFormatSupported(nullptr, pcmType, &supported));
    CHECK_TRUE(supported == pcmType);
    supported->Release();
    supported = reinterpret_cast<IAudioMediaType*>(static_cast<ULONG_PTR>(1));
    CHECK_TRUE(validApo->IsInputFormatSupported(floatType, pcmType, &supported) == APOERR_FORMAT_NOT_SUPPORTED);
    CHECK_TRUE(supported == nullptr);
    supported = reinterpret_cast<IAudioMediaType*>(static_cast<ULONG_PTR>(1));
    CHECK_TRUE(validApo->IsOutputFormatSupported(floatType, pcmType, &supported) == APOERR_FORMAT_NOT_SUPPORTED);
    CHECK_TRUE(supported == nullptr);
    CHECK_TRUE(validApo->IsInputFormatSupported(nullptr, nullptr, &supported) == E_POINTER);
    CHECK_TRUE(validApo->IsOutputFormatSupported(nullptr, floatType, nullptr) == E_POINTER);

    // WAVEFORMATEXTENSIBLE must describe IEEE float32 consistently, including
    // valid-bit depth and a channel mask whose population matches channel count.
    static const GUID kIeeeFloatSubFormat =
        {0x00000003, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71}};
    static const GUID kPcmSubFormat =
        {0x00000001, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71}};
    auto* extensibleStereo = new TestAudioMediaType(2, 48000, 3, 32, kIeeeFloatSubFormat);
    auto* extensibleBadMask = new TestAudioMediaType(2, 48000, 1, 32, kIeeeFloatSubFormat);
    auto* extensibleBadValidBits = new TestAudioMediaType(2, 48000, 3, 24, kIeeeFloatSubFormat);
    auto* extensiblePcm = new TestAudioMediaType(2, 48000, 3, 32, kPcmSubFormat);
    auto* extensibleOtherMask = new TestAudioMediaType(2, 48000, 12, 32, kIeeeFloatSubFormat);
    supported = nullptr;
    CHECK_HR(validApo->IsInputFormatSupported(nullptr, extensibleStereo, &supported));
    CHECK_TRUE(supported == extensibleStereo);
    supported->Release();
    supported = nullptr;
    CHECK_HR(validApo->IsOutputFormatSupported(extensibleStereo, extensibleStereo, &supported));
    CHECK_TRUE(supported == extensibleStereo);
    supported->Release();
    supported = reinterpret_cast<IAudioMediaType*>(static_cast<ULONG_PTR>(1));
    CHECK_TRUE(validApo->IsInputFormatSupported(nullptr, extensibleBadMask, &supported) == APOERR_FORMAT_NOT_SUPPORTED);
    CHECK_TRUE(supported == nullptr);
    supported = reinterpret_cast<IAudioMediaType*>(static_cast<ULONG_PTR>(1));
    CHECK_TRUE(validApo->IsInputFormatSupported(nullptr, extensibleBadValidBits, &supported) == APOERR_FORMAT_NOT_SUPPORTED);
    CHECK_TRUE(supported == nullptr);
    supported = nullptr;
    CHECK_HR(validApo->IsInputFormatSupported(nullptr, extensiblePcm, &supported));
    CHECK_TRUE(supported == extensiblePcm);
    supported->Release();
    supported = nullptr;
    CHECK_HR(validApo->IsOutputFormatSupported(nullptr, extensiblePcm, &supported));
    CHECK_TRUE(supported == extensiblePcm);
    supported->Release();
    supported = reinterpret_cast<IAudioMediaType*>(static_cast<ULONG_PTR>(1));
    CHECK_TRUE(validApo->IsInputFormatSupported(extensibleOtherMask, extensibleStereo, &supported) == APOERR_FORMAT_NOT_SUPPORTED);
    CHECK_TRUE(supported == nullptr);
    extensibleOtherMask->Release();
    extensiblePcm->Release();
    extensibleBadValidBits->Release();
    extensibleBadMask->Release();
    extensibleStereo->Release();

    IAudioProcessingObjectConfiguration* validConfig = nullptr;
    CHECK_HR(validApo->QueryInterface(__uuidof(IAudioProcessingObjectConfiguration),
                                      reinterpret_cast<void**>(&validConfig)));
    CHECK_TRUE(validConfig->LockForProcess(0, nullptr, 0, nullptr) == APOERR_NUM_CONNECTIONS_INVALID);
    CHECK_TRUE(validConfig->LockForProcess(1, nullptr, 1, nullptr) == E_POINTER);

    // Isolate StartBridge's config/status/log files under a unique temporary
    // ProgramData root and explicitly disable UDP workers for this smoke test.
    wchar_t oldProgramData[MAX_PATH] = {};
    const DWORD oldProgramDataLength = GetEnvironmentVariableW(
        L"ProgramData", oldProgramData, ARRAYSIZE(oldProgramData));
    wchar_t tempRoot[MAX_PATH] = {};
    DWORD tempLength = GetTempPathW(ARRAYSIZE(tempRoot), tempRoot);
    CHECK_TRUE(tempLength > 0 && tempLength < ARRAYSIZE(tempRoot));
    GUID tempGuid{};
    CHECK_HR(CoCreateGuid(&tempGuid));
    wchar_t guidText[40] = {};
    CHECK_TRUE(StringFromGUID2(tempGuid, guidText, ARRAYSIZE(guidText)) > 0);
    wcscat_s(tempRoot, L"MicBridgeAPO-Smoke-");
    wcscat_s(tempRoot, guidText);
    CHECK_TRUE(CreateDirectoryW(tempRoot, nullptr) != FALSE);
    CHECK_TRUE(SetEnvironmentVariableW(L"ProgramData", tempRoot) != FALSE);
    wchar_t dataDir[MAX_PATH] = {};
    swprintf_s(dataDir, L"%s\\MicBridgeAPO", tempRoot);
    CHECK_TRUE(CreateDirectoryW(dataDir, nullptr) != FALSE);
    wchar_t iniPath[MAX_PATH] = {};
    swprintf_s(iniPath, L"%s\\MicBridge.ini", dataDir);
    HANDLE iniFile = CreateFileW(iniPath, GENERIC_WRITE, 0, nullptr, CREATE_NEW,
                                 FILE_ATTRIBUTE_NORMAL, nullptr);
    CHECK_TRUE(iniFile != INVALID_HANDLE_VALUE);
    const char disabledConfig[] = "[Bridge]\r\nEnabled=0\r\n";
    DWORD configWritten = 0;
    const BOOL configOk = WriteFile(iniFile, disabledConfig,
                                    static_cast<DWORD>(sizeof(disabledConfig) - 1),
                                    &configWritten, nullptr);
    CloseHandle(iniFile);
    CHECK_TRUE(configOk && configWritten == sizeof(disabledConfig) - 1);

    APO_CONNECTION_DESCRIPTOR inputDescriptor{};
    inputDescriptor.pFormat = floatType;
    inputDescriptor.u32MaxFrameCount = 480;
    inputDescriptor.u32Signature = APO_CONNECTION_DESCRIPTOR_SIGNATURE;
    APO_CONNECTION_DESCRIPTOR outputDescriptor{};
    outputDescriptor.pFormat = floatType;
    outputDescriptor.u32MaxFrameCount = 480;
    outputDescriptor.u32Signature = APO_CONNECTION_DESCRIPTOR_SIGNATURE;
    APO_CONNECTION_DESCRIPTOR* inputDescriptors[] = { &inputDescriptor };
    APO_CONNECTION_DESCRIPTOR* outputDescriptors[] = { &outputDescriptor };
    const HRESULT initialLockHr = validConfig->LockForProcess(1, inputDescriptors, 1, outputDescriptors);
    if (FAILED(initialLockHr)) {
        wchar_t diagnosticLogPath[MAX_PATH] = {};
        swprintf_s(diagnosticLogPath, L"%s\\Logs\\MicBridge.log", dataDir);
        HANDLE diagnosticLog = CreateFileW(diagnosticLogPath, GENERIC_READ,
            FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr, OPEN_EXISTING,
            FILE_ATTRIBUTE_NORMAL, nullptr);
        if (diagnosticLog != INVALID_HANDLE_VALUE) {
            char diagnosticText[32768] = {};
            DWORD diagnosticBytes = 0;
            if (ReadFile(diagnosticLog, diagnosticText, sizeof(diagnosticText) - 1,
                         &diagnosticBytes, nullptr) && diagnosticBytes) {
                std::printf("MicBridge diagnostic log before first LockForProcess failure:\\n%.*s\\n",
                    static_cast<int>(diagnosticBytes), diagnosticText);
            }
            CloseHandle(diagnosticLog);
        }
        std::printf("FAIL initial LockForProcess -> 0x%08X\\n", (unsigned)initialLockHr);
        return 1;
    }

    // This smoke APO was initialized with a valid system-effects payload but
    // without a real endpoint identity. It must explain why no per-endpoint
    // status file was published, and must never create a shared status.txt.
    wchar_t diagnosticLogPath[MAX_PATH] = {};
    swprintf_s(diagnosticLogPath, L"%s\\Logs\\MicBridge.log", dataDir);
    HANDLE diagnosticLog = CreateFileW(diagnosticLogPath, GENERIC_READ,
        FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr, OPEN_EXISTING,
        FILE_ATTRIBUTE_NORMAL, nullptr);
    CHECK_TRUE(diagnosticLog != INVALID_HANDLE_VALUE);
    char diagnosticText[32768] = {};
    DWORD diagnosticBytes = 0;
    CHECK_TRUE(ReadFile(diagnosticLog, diagnosticText, sizeof(diagnosticText) - 1,
                        &diagnosticBytes, nullptr) != FALSE);
    CloseHandle(diagnosticLog);
    CHECK_TRUE(diagnosticBytes > 0);
    CHECK_TRUE(std::strstr(diagnosticText,
        "WriteStatus failed: endpoint identity unavailable") != nullptr);

    // APO lifecycle and status-failure details must also reach the independent
    // backend log, even though this test instance has no endpoint identity.
    wchar_t backendLogPath[MAX_PATH] = {};
    swprintf_s(backendLogPath, L"%s\\Logs\\MicBridge-Backend.log", dataDir);
    HANDLE backendLog = CreateFileW(backendLogPath, GENERIC_READ,
        FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr, OPEN_EXISTING,
        FILE_ATTRIBUTE_NORMAL, nullptr);
    CHECK_TRUE(backendLog != INVALID_HANDLE_VALUE);
    char backendDiagnosticText[32768] = {};
    DWORD backendDiagnosticBytes = 0;
    CHECK_TRUE(ReadFile(backendLog, backendDiagnosticText,
        sizeof(backendDiagnosticText) - 1, &backendDiagnosticBytes, nullptr) != FALSE);
    CloseHandle(backendLog);
    CHECK_TRUE(backendDiagnosticBytes > 0);
    CHECK_TRUE(std::strstr(backendDiagnosticText, "[APO]") != nullptr);
    CHECK_TRUE(std::strstr(backendDiagnosticText,
        "WriteStatus failed: endpoint identity unavailable") != nullptr);
    CHECK_TRUE(std::strstr(backendDiagnosticText, "LockForProcess ENTER") != nullptr);

    // Exercise a real APO startup rejection and require its diagnostic to be
    // mirrored to MicBridge-Backend.log, not merely the primary APO log.
    HANDLE invalidConfigFile = CreateFileW(iniPath, GENERIC_WRITE, 0, nullptr,
        CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
    CHECK_TRUE(invalidConfigFile != INVALID_HANDLE_VALUE);
    const char invalidBridgeConfig[] = "[Bridge]\r\nEnabled=1\r\nPort=0\r\n";
    DWORD invalidConfigWritten = 0;
    const BOOL invalidConfigWriteOk = WriteFile(invalidConfigFile, invalidBridgeConfig,
        static_cast<DWORD>(sizeof(invalidBridgeConfig) - 1), &invalidConfigWritten, nullptr);
    CloseHandle(invalidConfigFile);
    CHECK_TRUE(invalidConfigWriteOk != FALSE);
    CHECK_TRUE(invalidConfigWritten == sizeof(invalidBridgeConfig) - 1);

    IAudioProcessingObject* rejectedApo = nullptr;
    CHECK_HR(factory->CreateInstance(nullptr, __uuidof(IAudioProcessingObject),
        reinterpret_cast<void**>(&rejectedApo)));
    IAudioProcessingObjectConfiguration* rejectedConfig = nullptr;
    CHECK_HR(rejectedApo->QueryInterface(__uuidof(IAudioProcessingObjectConfiguration),
        reinterpret_cast<void**>(&rejectedConfig)));
    // Use the accepted Windows system-effects payload; a zero-length
    // legacy/discovery initialization deliberately disables bridge startup.
    CHECK_HR(rejectedApo->Initialize(sizeof(good), reinterpret_cast<BYTE*>(&good)));
    CHECK_HR(rejectedConfig->LockForProcess(1, inputDescriptors, 1, outputDescriptors));
    CHECK_HR(rejectedConfig->UnlockForProcess());
    rejectedConfig->Release();
    rejectedApo->Release();

    backendLog = CreateFileW(backendLogPath, GENERIC_READ,
        FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr, OPEN_EXISTING,
        FILE_ATTRIBUTE_NORMAL, nullptr);
    CHECK_TRUE(backendLog != INVALID_HANDLE_VALUE);
    ZeroMemory(backendDiagnosticText, sizeof(backendDiagnosticText));
    backendDiagnosticBytes = 0;
    CHECK_TRUE(ReadFile(backendLog, backendDiagnosticText,
        sizeof(backendDiagnosticText) - 1, &backendDiagnosticBytes, nullptr) != FALSE);
    CloseHandle(backendLog);
    CHECK_TRUE(backendDiagnosticBytes > 0);
    CHECK_TRUE(std::strstr(backendDiagnosticText, "Invalid bridge configuration:") != nullptr);

    wchar_t statusDir[MAX_PATH] = {};
    swprintf_s(statusDir, L"%s\\status", dataDir);
    CHECK_TRUE(GetFileAttributesW(statusDir) == INVALID_FILE_ATTRIBUTES);

    // BUFFER_INVALID must not be dereferenced or copied to the output. The
    // backing address is valid, but the property state says it is unusable.
    IAudioProcessingObjectRT* validRt = nullptr;
    CHECK_HR(validApo->QueryInterface(__uuidof(IAudioProcessingObjectRT),
                                      reinterpret_cast<void**>(&validRt)));
    float invalidOutputSamples[4] = { 0.125f, -0.25f, 0.5f, -0.75f };
    const float invalidOutputBefore[4] = {
        invalidOutputSamples[0], invalidOutputSamples[1],
        invalidOutputSamples[2], invalidOutputSamples[3]
    };
    float invalidInputSamples[4] = { 0.9f, -0.8f, 0.7f, -0.6f };
    APO_CONNECTION_PROPERTY invalidInputProperty{};
    invalidInputProperty.pBuffer = reinterpret_cast<UINT_PTR>(invalidInputSamples);
    invalidInputProperty.u32ValidFrameCount = 4;
    invalidInputProperty.u32BufferFlags = BUFFER_INVALID;
    APO_CONNECTION_PROPERTY invalidOutputProperty{};
    invalidOutputProperty.pBuffer = reinterpret_cast<UINT_PTR>(invalidOutputSamples);
    invalidOutputProperty.u32ValidFrameCount = 0;
    invalidOutputProperty.u32BufferFlags = BUFFER_SILENT;
    APO_CONNECTION_PROPERTY* invalidInputProperties[] = { &invalidInputProperty };
    APO_CONNECTION_PROPERTY* invalidOutputProperties[] = { &invalidOutputProperty };
    validRt->APOProcess(1, invalidInputProperties, 1, invalidOutputProperties);
    CHECK_TRUE(invalidOutputProperty.u32ValidFrameCount == 0);
    CHECK_TRUE(invalidOutputProperty.u32BufferFlags == BUFFER_SILENT);
    CHECK_TRUE(std::memcmp(invalidOutputSamples, invalidOutputBefore,
                           sizeof(invalidOutputSamples)) == 0);

    // BUFFER_VALID must pass through unchanged when the bridge is disabled.
    float validInputSamples[4] = { -0.9f, -0.1f, 0.3f, 0.95f };
    float validOutputSamples[4] = {};
    APO_CONNECTION_PROPERTY validInputProperty{};
    validInputProperty.pBuffer = reinterpret_cast<UINT_PTR>(validInputSamples);
    validInputProperty.u32ValidFrameCount = 4;
    validInputProperty.u32BufferFlags = BUFFER_VALID;
    APO_CONNECTION_PROPERTY validOutputProperty{};
    validOutputProperty.pBuffer = reinterpret_cast<UINT_PTR>(validOutputSamples);
    validOutputProperty.u32ValidFrameCount = 0;
    validOutputProperty.u32BufferFlags = BUFFER_INVALID;
    APO_CONNECTION_PROPERTY* validInputProperties[] = { &validInputProperty };
    APO_CONNECTION_PROPERTY* validOutputProperties[] = { &validOutputProperty };
    validRt->APOProcess(1, validInputProperties, 1, validOutputProperties);
    CHECK_TRUE(validOutputProperty.u32ValidFrameCount == 4);
    CHECK_TRUE(validOutputProperty.u32BufferFlags == BUFFER_VALID);
    CHECK_TRUE(std::memcmp(validInputSamples, validOutputSamples,
                           sizeof(validInputSamples)) == 0);

    // BUFFER_SILENT must produce a silent output without reading/copying
    // uninitialized input samples.
    float silentInputSamples[4] = { 1.0f, -1.0f, 0.5f, -0.5f };
    float silentOutputSamples[4] = { 0.25f, 0.25f, 0.25f, 0.25f };
    APO_CONNECTION_PROPERTY silentInputProperty{};
    silentInputProperty.pBuffer = reinterpret_cast<UINT_PTR>(silentInputSamples);
    silentInputProperty.u32ValidFrameCount = 4;
    silentInputProperty.u32BufferFlags = BUFFER_SILENT;
    APO_CONNECTION_PROPERTY silentOutputProperty{};
    silentOutputProperty.pBuffer = reinterpret_cast<UINT_PTR>(silentOutputSamples);
    silentOutputProperty.u32ValidFrameCount = 0;
    silentOutputProperty.u32BufferFlags = BUFFER_INVALID;
    APO_CONNECTION_PROPERTY* silentInputProperties[] = { &silentInputProperty };
    APO_CONNECTION_PROPERTY* silentOutputProperties[] = { &silentOutputProperty };
    validRt->APOProcess(1, silentInputProperties, 1, silentOutputProperties);
    CHECK_TRUE(silentOutputProperty.u32ValidFrameCount == 4);
    CHECK_TRUE(silentOutputProperty.u32BufferFlags == BUFFER_SILENT);
    // With BUFFER_SILENT the sample memory is undefined; the flag and frame
    // count are the contract, so do not assert on the backing bytes.
    CHECK_HR(validConfig->UnlockForProcess());

    // Exercise a complete PCM16 LockForProcess -> APOProcess -> Unlock cycle.
    // The bridge is disabled, so the APO must decode internally and encode a
    // bit-identical pass-through result in the negotiated native format.
    APO_CONNECTION_DESCRIPTOR pcmInputDescriptor{};
    pcmInputDescriptor.pFormat = pcmType;
    pcmInputDescriptor.u32MaxFrameCount = 480;
    pcmInputDescriptor.u32Signature = APO_CONNECTION_DESCRIPTOR_SIGNATURE;
    APO_CONNECTION_DESCRIPTOR pcmOutputDescriptor{};
    pcmOutputDescriptor.pFormat = pcmType;
    pcmOutputDescriptor.u32MaxFrameCount = 480;
    pcmOutputDescriptor.u32Signature = APO_CONNECTION_DESCRIPTOR_SIGNATURE;
    APO_CONNECTION_DESCRIPTOR* pcmInputDescriptors[] = { &pcmInputDescriptor };
    APO_CONNECTION_DESCRIPTOR* pcmOutputDescriptors[] = { &pcmOutputDescriptor };
    CHECK_HR(validConfig->LockForProcess(1, pcmInputDescriptors, 1, pcmOutputDescriptors));
    int16_t pcmInputSamples[4] = { -32768, -12000, 12345, 32767 };
    int16_t pcmOutputSamples[4] = {};
    APO_CONNECTION_PROPERTY pcmInputProperty{};
    pcmInputProperty.pBuffer = reinterpret_cast<UINT_PTR>(pcmInputSamples);
    pcmInputProperty.u32ValidFrameCount = 4;
    pcmInputProperty.u32BufferFlags = BUFFER_VALID;
    APO_CONNECTION_PROPERTY pcmOutputProperty{};
    pcmOutputProperty.pBuffer = reinterpret_cast<UINT_PTR>(pcmOutputSamples);
    pcmOutputProperty.u32ValidFrameCount = 0;
    pcmOutputProperty.u32BufferFlags = BUFFER_INVALID;
    APO_CONNECTION_PROPERTY* pcmInputProperties[] = { &pcmInputProperty };
    APO_CONNECTION_PROPERTY* pcmOutputProperties[] = { &pcmOutputProperty };
    validRt->APOProcess(1, pcmInputProperties, 1, pcmOutputProperties);
    CHECK_TRUE(pcmOutputProperty.u32ValidFrameCount == 4);
    CHECK_TRUE(pcmOutputProperty.u32BufferFlags == BUFFER_VALID);
    CHECK_TRUE(std::memcmp(pcmInputSamples, pcmOutputSamples, sizeof(pcmInputSamples)) == 0);
    CHECK_HR(validConfig->UnlockForProcess());

    // Also verify the PCM16 lifecycle at 44.1 and 96 kHz; the converter's
    // encoding is rate-independent, but APO negotiation must preserve each rate.
    const DWORD pcm16TargetRates[] = { 44100u, 96000u };
    for (DWORD rateIndex = 0; rateIndex < ARRAYSIZE(pcm16TargetRates); ++rateIndex) {
        const DWORD rate = pcm16TargetRates[rateIndex];
        auto* pcm16RateType = new TestAudioMediaType(16, WAVE_FORMAT_PCM, 1, rate);
        APO_CONNECTION_DESCRIPTOR rateInDesc{};
        rateInDesc.pFormat = pcm16RateType;
        rateInDesc.u32MaxFrameCount = 480;
        rateInDesc.u32Signature = APO_CONNECTION_DESCRIPTOR_SIGNATURE;
        APO_CONNECTION_DESCRIPTOR rateOutDesc{};
        rateOutDesc.pFormat = pcm16RateType;
        rateOutDesc.u32MaxFrameCount = 480;
        rateOutDesc.u32Signature = APO_CONNECTION_DESCRIPTOR_SIGNATURE;
        APO_CONNECTION_DESCRIPTOR* rateInDescs[] = { &rateInDesc };
        APO_CONNECTION_DESCRIPTOR* rateOutDescs[] = { &rateOutDesc };
        CHECK_HR(validConfig->LockForProcess(1, rateInDescs, 1, rateOutDescs));
        int16_t rateInput[4] = { -32768, -1234, 1234, 32767 };
        int16_t rateOutput[4] = {};
        APO_CONNECTION_PROPERTY rateInputProperty{};
        rateInputProperty.pBuffer = reinterpret_cast<UINT_PTR>(rateInput);
        rateInputProperty.u32ValidFrameCount = 4;
        rateInputProperty.u32BufferFlags = BUFFER_VALID;
        APO_CONNECTION_PROPERTY rateOutputProperty{};
        rateOutputProperty.pBuffer = reinterpret_cast<UINT_PTR>(rateOutput);
        rateOutputProperty.u32BufferFlags = BUFFER_INVALID;
        APO_CONNECTION_PROPERTY* rateInputs[] = { &rateInputProperty };
        APO_CONNECTION_PROPERTY* rateOutputs[] = { &rateOutputProperty };
        validRt->APOProcess(1, rateInputs, 1, rateOutputs);
        CHECK_TRUE(rateOutputProperty.u32ValidFrameCount == 4);
        CHECK_TRUE(rateOutputProperty.u32BufferFlags == BUFFER_VALID);
        CHECK_TRUE(std::memcmp(rateInput, rateOutput, sizeof(rateInput)) == 0);
        CHECK_HR(validConfig->UnlockForProcess());
        pcm16RateType->Release();
    }

    // Exercise packed PCM24 at the three target capture rates.
    const DWORD targetRates[] = { 44100, 48000, 96000 };
    const uint8_t packed24Input[] = {
        0x00, 0x00, 0x80,  // -8388608
        0xff, 0xff, 0xff,  // -1
        0x00, 0x00, 0x00,  // 0
        0xff, 0xff, 0x7f   // +8388607
    };
    for (DWORD rate : targetRates) {
        auto* pcm24Type = new TestAudioMediaType(24, WAVE_FORMAT_PCM, 1, rate);
        APO_CONNECTION_DESCRIPTOR pcm24InDesc{};
        pcm24InDesc.pFormat = pcm24Type;
        pcm24InDesc.u32MaxFrameCount = 480;
        pcm24InDesc.u32Signature = APO_CONNECTION_DESCRIPTOR_SIGNATURE;
        APO_CONNECTION_DESCRIPTOR pcm24OutDesc{};
        pcm24OutDesc.pFormat = pcm24Type;
        pcm24OutDesc.u32MaxFrameCount = 480;
        pcm24OutDesc.u32Signature = APO_CONNECTION_DESCRIPTOR_SIGNATURE;
        APO_CONNECTION_DESCRIPTOR* pcm24InDescs[] = { &pcm24InDesc };
        APO_CONNECTION_DESCRIPTOR* pcm24OutDescs[] = { &pcm24OutDesc };
        CHECK_HR(validConfig->LockForProcess(1, pcm24InDescs, 1, pcm24OutDescs));
        uint8_t packed24Output[sizeof(packed24Input)]{};
        APO_CONNECTION_PROPERTY pcm24InProperty{};
        pcm24InProperty.pBuffer = reinterpret_cast<UINT_PTR>(const_cast<uint8_t*>(packed24Input));
        pcm24InProperty.u32ValidFrameCount = 4;
        pcm24InProperty.u32BufferFlags = BUFFER_VALID;
        APO_CONNECTION_PROPERTY pcm24OutProperty{};
        pcm24OutProperty.pBuffer = reinterpret_cast<UINT_PTR>(packed24Output);
        pcm24OutProperty.u32ValidFrameCount = 0;
        pcm24OutProperty.u32BufferFlags = BUFFER_INVALID;
        APO_CONNECTION_PROPERTY* pcm24InProperties[] = { &pcm24InProperty };
        APO_CONNECTION_PROPERTY* pcm24OutProperties[] = { &pcm24OutProperty };
        validRt->APOProcess(1, pcm24InProperties, 1, pcm24OutProperties);
        CHECK_TRUE(pcm24OutProperty.u32ValidFrameCount == 4);
        CHECK_TRUE(pcm24OutProperty.u32BufferFlags == BUFFER_VALID);
        CHECK_TRUE(std::memcmp(packed24Input, packed24Output, sizeof(packed24Input)) == 0);
        CHECK_HR(validConfig->UnlockForProcess());
        pcm24Type->Release();
    }

    // Exercise 24 valid bits MSB-aligned in a 32-bit WAVEFORMATEXTENSIBLE
    // container; this must not be confused with packed three-byte PCM24.
    auto* pcm24In32Type = new TestAudioMediaType(1, 48000, SPEAKER_FRONT_CENTER,
                                                  24, kPcmSubFormat);
    APO_CONNECTION_DESCRIPTOR pcm24In32Desc{};
    pcm24In32Desc.pFormat = pcm24In32Type;
    pcm24In32Desc.u32MaxFrameCount = 480;
    pcm24In32Desc.u32Signature = APO_CONNECTION_DESCRIPTOR_SIGNATURE;
    APO_CONNECTION_DESCRIPTOR pcm24Out32Desc{};
    pcm24Out32Desc.pFormat = pcm24In32Type;
    pcm24Out32Desc.u32MaxFrameCount = 480;
    pcm24Out32Desc.u32Signature = APO_CONNECTION_DESCRIPTOR_SIGNATURE;
    APO_CONNECTION_DESCRIPTOR* pcm24In32Descs[] = { &pcm24In32Desc };
    APO_CONNECTION_DESCRIPTOR* pcm24Out32Descs[] = { &pcm24Out32Desc };
    CHECK_HR(validConfig->LockForProcess(1, pcm24In32Descs, 1, pcm24Out32Descs));
    const uint32_t pcm24In32Samples[] = {
        0x80000000u, 0xffffff00u, 0x00000000u, 0x7fffff00u
    };
    uint32_t pcm24Out32Samples[4]{};
    APO_CONNECTION_PROPERTY pcm24In32Property{};
    pcm24In32Property.pBuffer = reinterpret_cast<UINT_PTR>(
        const_cast<uint32_t*>(pcm24In32Samples));
    pcm24In32Property.u32ValidFrameCount = 4;
    pcm24In32Property.u32BufferFlags = BUFFER_VALID;
    APO_CONNECTION_PROPERTY pcm24Out32Property{};
    pcm24Out32Property.pBuffer = reinterpret_cast<UINT_PTR>(pcm24Out32Samples);
    pcm24Out32Property.u32ValidFrameCount = 0;
    pcm24Out32Property.u32BufferFlags = BUFFER_INVALID;
    APO_CONNECTION_PROPERTY* pcm24In32Properties[] = { &pcm24In32Property };
    APO_CONNECTION_PROPERTY* pcm24Out32Properties[] = { &pcm24Out32Property };
    validRt->APOProcess(1, pcm24In32Properties, 1, pcm24Out32Properties);
    CHECK_TRUE(pcm24Out32Property.u32ValidFrameCount == 4);
    CHECK_TRUE(pcm24Out32Property.u32BufferFlags == BUFFER_VALID);
    CHECK_TRUE(std::memcmp(pcm24In32Samples, pcm24Out32Samples,
                           sizeof(pcm24In32Samples)) == 0);
    CHECK_HR(validConfig->UnlockForProcess());
    pcm24In32Type->Release();

    // PCM32 lifecycle: the internal Float32 path has 24 bits of significand
    // precision, so use exactly representable PCM32 values for a bit-exact
    // pass-through assertion. Arbitrary PCM32 values are intentionally quantized.
    auto* pcm32Type = new TestAudioMediaType(32, WAVE_FORMAT_PCM, 1, 48000);
    APO_CONNECTION_DESCRIPTOR pcm32InDesc{};
    pcm32InDesc.pFormat = pcm32Type;
    pcm32InDesc.u32MaxFrameCount = 480;
    pcm32InDesc.u32Signature = APO_CONNECTION_DESCRIPTOR_SIGNATURE;
    APO_CONNECTION_DESCRIPTOR pcm32OutDesc{};
    pcm32OutDesc.pFormat = pcm32Type;
    pcm32OutDesc.u32MaxFrameCount = 480;
    pcm32OutDesc.u32Signature = APO_CONNECTION_DESCRIPTOR_SIGNATURE;
    APO_CONNECTION_DESCRIPTOR* pcm32InDescs[] = { &pcm32InDesc };
    APO_CONNECTION_DESCRIPTOR* pcm32OutDescs[] = { &pcm32OutDesc };
    CHECK_HR(validConfig->LockForProcess(1, pcm32InDescs, 1, pcm32OutDescs));
    const int32_t pcm32Input[] = {
        INT32_MIN, -123456768, 0, INT32_MAX - 127
    };
    int32_t pcm32Output[4]{};
    APO_CONNECTION_PROPERTY pcm32InProperty{};
    pcm32InProperty.pBuffer = reinterpret_cast<UINT_PTR>(const_cast<int32_t*>(pcm32Input));
    pcm32InProperty.u32ValidFrameCount = 4;
    pcm32InProperty.u32BufferFlags = BUFFER_VALID;
    APO_CONNECTION_PROPERTY pcm32OutProperty{};
    pcm32OutProperty.pBuffer = reinterpret_cast<UINT_PTR>(pcm32Output);
    pcm32OutProperty.u32BufferFlags = BUFFER_INVALID;
    APO_CONNECTION_PROPERTY* pcm32Inputs[] = { &pcm32InProperty };
    APO_CONNECTION_PROPERTY* pcm32Outputs[] = { &pcm32OutProperty };
    validRt->APOProcess(1, pcm32Inputs, 1, pcm32Outputs);
    CHECK_TRUE(pcm32OutProperty.u32ValidFrameCount == 4);
    CHECK_TRUE(pcm32OutProperty.u32BufferFlags == BUFFER_VALID);
    CHECK_TRUE(std::memcmp(pcm32Input, pcm32Output, sizeof(pcm32Input)) == 0);
    CHECK_HR(validConfig->UnlockForProcess());
    pcm32Type->Release();

    // IEEE Float32 WAVEFORMATEX lifecycle.
    auto* float32Type = new TestAudioMediaType(32, WAVE_FORMAT_IEEE_FLOAT, 1, 48000);
    APO_CONNECTION_DESCRIPTOR float32InDesc{};
    float32InDesc.pFormat = float32Type;
    float32InDesc.u32MaxFrameCount = 480;
    float32InDesc.u32Signature = APO_CONNECTION_DESCRIPTOR_SIGNATURE;
    APO_CONNECTION_DESCRIPTOR float32OutDesc{};
    float32OutDesc.pFormat = float32Type;
    float32OutDesc.u32MaxFrameCount = 480;
    float32OutDesc.u32Signature = APO_CONNECTION_DESCRIPTOR_SIGNATURE;
    APO_CONNECTION_DESCRIPTOR* float32InDescs[] = { &float32InDesc };
    APO_CONNECTION_DESCRIPTOR* float32OutDescs[] = { &float32OutDesc };
    CHECK_HR(validConfig->LockForProcess(1, float32InDescs, 1, float32OutDescs));
    const float float32Input[] = { -1.0f, -0.25f, 0.0f, 0.875f };
    float float32Output[4]{};
    APO_CONNECTION_PROPERTY float32InProperty{};
    float32InProperty.pBuffer = reinterpret_cast<UINT_PTR>(const_cast<float*>(float32Input));
    float32InProperty.u32ValidFrameCount = 4;
    float32InProperty.u32BufferFlags = BUFFER_VALID;
    APO_CONNECTION_PROPERTY float32OutProperty{};
    float32OutProperty.pBuffer = reinterpret_cast<UINT_PTR>(float32Output);
    float32OutProperty.u32BufferFlags = BUFFER_INVALID;
    APO_CONNECTION_PROPERTY* float32Inputs[] = { &float32InProperty };
    APO_CONNECTION_PROPERTY* float32Outputs[] = { &float32OutProperty };
    validRt->APOProcess(1, float32Inputs, 1, float32Outputs);
    CHECK_TRUE(float32OutProperty.u32ValidFrameCount == 4);
    CHECK_TRUE(float32OutProperty.u32BufferFlags == BUFFER_VALID);
    CHECK_TRUE(std::memcmp(float32Input, float32Output, sizeof(float32Input)) == 0);
    CHECK_HR(validConfig->UnlockForProcess());
    float32Type->Release();

    // WAVEFORMATEXTENSIBLE IEEE Float32 stereo lifecycle validates channel
    // interleaving and the channel-mask path without downmixing the output.
    auto* extensibleFloatType = new TestAudioMediaType(2, 48000, 3, 32, kIeeeFloatSubFormat);
    APO_CONNECTION_DESCRIPTOR extFloatInDesc{};
    extFloatInDesc.pFormat = extensibleFloatType;
    extFloatInDesc.u32MaxFrameCount = 480;
    extFloatInDesc.u32Signature = APO_CONNECTION_DESCRIPTOR_SIGNATURE;
    APO_CONNECTION_DESCRIPTOR extFloatOutDesc{};
    extFloatOutDesc.pFormat = extensibleFloatType;
    extFloatOutDesc.u32MaxFrameCount = 480;
    extFloatOutDesc.u32Signature = APO_CONNECTION_DESCRIPTOR_SIGNATURE;
    APO_CONNECTION_DESCRIPTOR* extFloatInDescs[] = { &extFloatInDesc };
    APO_CONNECTION_DESCRIPTOR* extFloatOutDescs[] = { &extFloatOutDesc };
    CHECK_HR(validConfig->LockForProcess(1, extFloatInDescs, 1, extFloatOutDescs));
    const float extFloatInput[] = { -0.9f, 0.8f, -0.3f, 0.2f, 0.1f, -0.7f, 0.6f, -0.5f };
    float extFloatOutput[ARRAYSIZE(extFloatInput)]{};
    APO_CONNECTION_PROPERTY extFloatInProperty{};
    extFloatInProperty.pBuffer = reinterpret_cast<UINT_PTR>(const_cast<float*>(extFloatInput));
    extFloatInProperty.u32ValidFrameCount = 4;
    extFloatInProperty.u32BufferFlags = BUFFER_VALID;
    APO_CONNECTION_PROPERTY extFloatOutProperty{};
    extFloatOutProperty.pBuffer = reinterpret_cast<UINT_PTR>(extFloatOutput);
    extFloatOutProperty.u32BufferFlags = BUFFER_INVALID;
    APO_CONNECTION_PROPERTY* extFloatInputs[] = { &extFloatInProperty };
    APO_CONNECTION_PROPERTY* extFloatOutputs[] = { &extFloatOutProperty };
    validRt->APOProcess(1, extFloatInputs, 1, extFloatOutputs);
    CHECK_TRUE(extFloatOutProperty.u32ValidFrameCount == 4);
    CHECK_TRUE(extFloatOutProperty.u32BufferFlags == BUFFER_VALID);
    CHECK_TRUE(std::memcmp(extFloatInput, extFloatOutput, sizeof(extFloatInput)) == 0);
    CHECK_HR(validConfig->UnlockForProcess());
    extensibleFloatType->Release();

    validRt->Release();
    validConfig->Release();

    SetEnvironmentVariableW(L"ProgramData",
        oldProgramDataLength > 0 && oldProgramDataLength < ARRAYSIZE(oldProgramData)
            ? oldProgramData : nullptr);
    DeleteFileW(iniPath);
    wchar_t logPath[MAX_PATH] = {};
    wchar_t logsDir[MAX_PATH] = {};
    swprintf_s(logPath, L"%s\\Logs\\MicBridge.log", dataDir);
    swprintf_s(logsDir, L"%s\\Logs", dataDir);
    DeleteFileW(logPath);
    RemoveDirectoryW(logsDir);
    RemoveDirectoryW(dataDir);
    RemoveDirectoryW(tempRoot);

    pcmType->Release();
    floatType->Release();
    validApo->Release();

    // Prove server locks alone keep the module alive after the factory ref is released.
    CHECK_HR(factory->LockServer(TRUE));
    CHECK_HR(factory->LockServer(TRUE));
    factory->Release();
    factory = nullptr;
    CHECK_TRUE(canUnload() == S_FALSE);

    IClassFactory* unlockFactory = nullptr;
    CHECK_HR(getClassObject(CLSID_MicBridgeAPO, IID_IClassFactory,
                            reinterpret_cast<void**>(&unlockFactory)));
    CHECK_HR(unlockFactory->LockServer(FALSE));
    CHECK_TRUE(canUnload() == S_FALSE);
    CHECK_HR(unlockFactory->LockServer(FALSE));
    CHECK_TRUE(unlockFactory->LockServer(FALSE) == E_UNEXPECTED);
    unlockFactory->Release();
    CHECK_HR(canUnload());
    CoUninitialize();
    FreeLibrary(module);

    std::puts("PASS: COM factory refs, LockServer balancing, APO interfaces, registration properties, and Initialize validation");
    return 0;
}
