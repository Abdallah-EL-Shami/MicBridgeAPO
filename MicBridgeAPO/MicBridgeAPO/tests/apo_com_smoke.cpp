#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <objbase.h>
#include <audioenginebaseapo.h>
#include <audiomediatype.h>
#include "../src/audio_sample_converter.h"

#include <atomic>
#include <cstdio>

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
        return E_NOTIMPL;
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
    supported = reinterpret_cast<IAudioMediaType*>(static_cast<ULONG_PTR>(1));
    CHECK_TRUE(validApo->IsInputFormatSupported(extensibleOtherMask, extensibleStereo, &supported) == APOERR_FORMAT_NOT_SUPPORTED);
    CHECK_TRUE(supported == nullptr);
    // The APO accepts valid signed PCM containers and preserves exact format negotiation.
    auto* pcm24Packed = new TestAudioMediaType(24, WAVE_FORMAT_PCM);
    supported = nullptr;
    CHECK_HR(validApo->IsInputFormatSupported(nullptr, pcm24Packed, &supported));
    CHECK_TRUE(supported == pcm24Packed);
    supported->Release();
    pcm24Packed->Release();

    // Exercise sample conversion independently of COM: signed endpoints,
    // packed 24-bit sign extension, and 24 valid bits MSB-aligned in 32 bits.
    mb_audio::Format fmt16{};
    WAVEFORMATEX wf16{};
    wf16.wFormatTag=WAVE_FORMAT_PCM; wf16.nChannels=1; wf16.nSamplesPerSec=48000;
    wf16.wBitsPerSample=16; wf16.nBlockAlign=2; wf16.nAvgBytesPerSec=96000;
    CHECK_TRUE(mb_audio::Describe(&wf16,fmt16));
    const uint8_t pcm16[]={0x00,0x80,0xff,0x7f,0x00,0x00};
    float decoded16[3]{};
    CHECK_TRUE(mb_audio::Decode(pcm16,decoded16,3,fmt16));
    CHECK_TRUE(decoded16[0] == -1.0f && decoded16[1] > 0.9999f && decoded16[2] == 0.0f);
    uint8_t encoded16[6]{};
    CHECK_TRUE(mb_audio::Encode(decoded16,encoded16,3,fmt16));
    CHECK_TRUE(std::memcmp(pcm16,encoded16,sizeof(pcm16))==0);

    mb_audio::Format fmt24{};
    WAVEFORMATEX wf24{};
    wf24.wFormatTag=WAVE_FORMAT_PCM; wf24.nChannels=1; wf24.nSamplesPerSec=48000;
    wf24.wBitsPerSample=24; wf24.nBlockAlign=3; wf24.nAvgBytesPerSec=144000;
    CHECK_TRUE(mb_audio::Describe(&wf24,fmt24));
    const uint8_t pcm24[]={0x00,0x00,0x80,0xff,0xff,0x7f};
    float decoded24[2]{};
    CHECK_TRUE(mb_audio::Decode(pcm24,decoded24,2,fmt24));
    CHECK_TRUE(decoded24[0] == -1.0f && decoded24[1] > 0.99999f);
    uint8_t encoded24[6]{};
    CHECK_TRUE(mb_audio::Encode(decoded24,encoded24,2,fmt24));
    CHECK_TRUE(std::memcmp(pcm24,encoded24,sizeof(pcm24))==0);

    WAVEFORMATEX wf32{};
    wf32.wFormatTag=WAVE_FORMAT_PCM; wf32.nChannels=1; wf32.nSamplesPerSec=48000;
    wf32.wBitsPerSample=32; wf32.nBlockAlign=4; wf32.nAvgBytesPerSec=192000;
    mb_audio::Format fmt32{};
    CHECK_TRUE(mb_audio::Describe(&wf32,fmt32));
    const uint8_t pcm32[]={0x00,0x00,0x00,0x80,0xff,0xff,0xff,0x7f};
    float decoded32[2]{};
    CHECK_TRUE(mb_audio::Decode(pcm32,decoded32,2,fmt32));
    CHECK_TRUE(decoded32[0] == -1.0f && decoded32[1] > 0.999999f);
    uint8_t encoded32[8]{};
    CHECK_TRUE(mb_audio::Encode(decoded32,encoded32,2,fmt32));
    CHECK_TRUE(std::memcmp(pcm32,encoded32,sizeof(pcm32))==0);

    WAVEFORMATEXTENSIBLE wf24in32{};
    wf24in32.Format.wFormatTag=WAVE_FORMAT_EXTENSIBLE;
    wf24in32.Format.nChannels=1; wf24in32.Format.nSamplesPerSec=48000;
    wf24in32.Format.wBitsPerSample=32; wf24in32.Format.nBlockAlign=4;
    wf24in32.Format.nAvgBytesPerSec=192000; wf24in32.Format.cbSize=22;
    wf24in32.Samples.wValidBitsPerSample=24;
    wf24in32.SubFormat=kPcmSubFormat;
    mb_audio::Format fmt24in32{};
    CHECK_TRUE(mb_audio::Describe(&wf24in32.Format,fmt24in32));
    const uint8_t aligned24[]={0x00,0x00,0x80,0x00,0xff,0xff,0x7f,0x00};
    float decoded24in32[2]{};
    CHECK_TRUE(mb_audio::Decode(aligned24,decoded24in32,2,fmt24in32));
    CHECK_TRUE(decoded24in32[0] == -1.0f && decoded24in32[1] > 0.99999f);
    uint8_t encoded24in32[8]{};
    CHECK_TRUE(mb_audio::Encode(decoded24in32,encoded24in32,2,fmt24in32));
    CHECK_TRUE(std::memcmp(aligned24,encoded24in32,sizeof(aligned24))==0);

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
    APO_CONNECTION_DESCRIPTOR outputDescriptor{};
    outputDescriptor.pFormat = floatType;
    outputDescriptor.u32MaxFrameCount = 480;
    APO_CONNECTION_DESCRIPTOR* inputDescriptors[] = { &inputDescriptor };
    APO_CONNECTION_DESCRIPTOR* outputDescriptors[] = { &outputDescriptor };
    CHECK_HR(validConfig->LockForProcess(1, inputDescriptors, 1, outputDescriptors));
    CHECK_HR(validConfig->UnlockForProcess());
    validConfig->Release();

    SetEnvironmentVariableW(L"ProgramData",
        oldProgramDataLength > 0 && oldProgramDataLength < ARRAYSIZE(oldProgramData)
            ? oldProgramData : nullptr);
    DeleteFileW(iniPath);
    wchar_t logPath[MAX_PATH] = {};
    wchar_t statusPath[MAX_PATH] = {};
    swprintf_s(logPath, L"%s\\MicBridge.log", dataDir);
    swprintf_s(statusPath, L"%s\\status.txt", dataDir);
    DeleteFileW(logPath);
    DeleteFileW(statusPath);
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
