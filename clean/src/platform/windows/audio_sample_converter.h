#pragma once
// Allocation-free PCM/IEEE-float conversion for the APO real-time path.
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#include <mmreg.h>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <limits>

namespace mb_audio {
enum class SampleKind : uint8_t { PcmSigned, Float32 };
struct Format {
    SampleKind kind = SampleKind::PcmSigned;
    uint16_t channels = 0;
    uint16_t containerBits = 0;
    uint16_t validBits = 0;
    uint16_t blockAlign = 0;
    uint32_t sampleRate = 0;
    uint32_t avgBytesPerSec = 0;
    uint32_t channelMask = 0;
    bool extensible = false;
};
inline uint32_t PopCount(uint32_t v) noexcept {
    uint32_t n=0; while(v){ n += v & 1u; v >>= 1; } return n;
}
inline bool Describe(const WAVEFORMATEX* w, Format& out) noexcept {
    if (!w || !w->nChannels || w->nChannels > 8 || w->nSamplesPerSec < 8000 ||
        w->nSamplesPerSec > 384000) return false;
    Format f{};
    f.channels=w->nChannels; f.containerBits=w->wBitsPerSample;
    f.sampleRate=w->nSamplesPerSec; f.blockAlign=w->nBlockAlign;
    f.avgBytesPerSec=w->nAvgBytesPerSec;
    if (w->nBlockAlign == 0) return false;
    bool pcm=false, ieee=false;
    if (w->wFormatTag == WAVE_FORMAT_PCM) {
        if (w->cbSize != 0) return false;
        pcm=true; f.validBits=w->wBitsPerSample;
    } else if (w->wFormatTag == WAVE_FORMAT_IEEE_FLOAT) {
        if (w->cbSize != 0 || w->wBitsPerSample != 32) return false;
        ieee=true; f.validBits=32;
    } else if (w->wFormatTag == WAVE_FORMAT_EXTENSIBLE) {
        if (w->cbSize < 22) return false;
        const auto* e=reinterpret_cast<const WAVEFORMATEXTENSIBLE*>(w);
        static const GUID pcmGuid={0x00000001,0x0000,0x0010,{0x80,0x00,0x00,0xaa,0x00,0x38,0x9b,0x71}};
        static const GUID floatGuid={0x00000003,0x0000,0x0010,{0x80,0x00,0x00,0xaa,0x00,0x38,0x9b,0x71}};
        pcm=IsEqualGUID(e->SubFormat,pcmGuid)!=FALSE;
        ieee=IsEqualGUID(e->SubFormat,floatGuid)!=FALSE;
        if (!pcm && !ieee) return false;
        f.extensible=true; f.validBits=e->Samples.wValidBitsPerSample;
        f.channelMask=e->dwChannelMask;
        if (f.channelMask && PopCount(f.channelMask)!=f.channels) return false;
    } else return false;
    if (ieee) {
        if (f.containerBits!=32 || f.validBits!=32) return false;
        f.kind=SampleKind::Float32;
    } else {
        if ((f.containerBits!=16 && f.containerBits!=24 && f.containerBits!=32) ||
            !f.validBits || f.validBits>f.containerBits) return false;
        f.kind=SampleKind::PcmSigned;
    }
    const uint32_t bytes=f.containerBits/8;
    if (w->nBlockAlign != f.channels*bytes) return false;
    if (w->nSamplesPerSec > UINT32_MAX/w->nBlockAlign ||
        w->nAvgBytesPerSec != w->nSamplesPerSec*w->nBlockAlign) return false;
    out=f; return true;
}
inline uint32_t ReadLE(const uint8_t* p, uint32_t bytes) noexcept {
    uint32_t v=0; for(uint32_t i=0;i<bytes;++i) v|=uint32_t(p[i])<<(8*i); return v;
}
inline void WriteLE(uint8_t* p,uint32_t bytes,uint32_t v) noexcept {
    for(uint32_t i=0;i<bytes;++i) p[i]=uint8_t(v>>(8*i));
}
inline float DecodeOne(const uint8_t* p,const Format& f) noexcept {
    if(f.kind==SampleKind::Float32) {
        float v; std::memcpy(&v,p,sizeof(v)); return std::isfinite(v)?v:0.0f;
    }
    const uint32_t bytes=f.containerBits/8;
    uint32_t raw=ReadLE(p,bytes);
    if(f.validBits<f.containerBits) raw >>= (f.containerBits-f.validBits); // WAVEFORMATEXTENSIBLE valid bits are MSB-aligned.
    const uint32_t mask=(f.validBits==32)?0xffffffffu:((uint32_t(1)<<f.validBits)-1u);
    raw &= mask;
    int64_t signedValue;
    const uint64_t sign=uint64_t(1)<<(f.validBits-1);
    signedValue=(raw&sign)?(static_cast<int64_t>(raw)-(int64_t(1)<<f.validBits)):static_cast<int64_t>(raw);
    return static_cast<float>(static_cast<double>(signedValue)/static_cast<double>(sign));
}
inline void EncodeOne(float sample,uint8_t* p,const Format& f) noexcept {
    if(f.kind==SampleKind::Float32) {
        const float v=std::isfinite(sample)?sample:0.0f;
        std::memcpy(p,&v,sizeof(v)); return;
    }
    const uint32_t bytes=f.containerBits/8;
    const int64_t scale=int64_t(1)<<(f.validBits-1);
    double x=std::isfinite(sample)?static_cast<double>(sample):0.0;
    if(x<=-1.0) x=-1.0;
    if(x>=1.0) x=1.0-1.0/static_cast<double>(scale);
    int64_t q=static_cast<int64_t>(std::llround(x*static_cast<double>(scale)));
    if(q < -scale) q=-scale;
    if(q > scale-1) q=scale-1;
    uint32_t raw=static_cast<uint32_t>(q);
    if(f.validBits<f.containerBits) raw <<= (f.containerBits-f.validBits);
    WriteLE(p,bytes,raw);
}
inline bool Decode(const void* source,float* destination,uint32_t frames,const Format& f) noexcept {
    if(!source || !destination || !frames) return false;
    const auto* in=static_cast<const uint8_t*>(source);
    const uint32_t bytes=f.containerBits/8;
    const uint64_t samples=uint64_t(frames)*f.channels;
    if(samples>SIZE_MAX/sizeof(float)) return false;
    for(uint64_t i=0;i<samples;++i) destination[i]=DecodeOne(in+i*bytes,f);
    return true;
}
inline bool Encode(const float* source,void* destination,uint32_t frames,const Format& f) noexcept {
    if(!source || !destination || !frames) return false;
    auto* out=static_cast<uint8_t*>(destination);
    const uint32_t bytes=f.containerBits/8;
    const uint64_t samples=uint64_t(frames)*f.channels;
    if(samples>SIZE_MAX/bytes) return false;
    for(uint64_t i=0;i<samples;++i) EncodeOne(source[i],out+i*bytes,f);
    return true;
}
} // namespace mb_audio
