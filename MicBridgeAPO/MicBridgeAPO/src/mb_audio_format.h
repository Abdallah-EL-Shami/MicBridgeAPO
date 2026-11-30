// mb_audio_format.h - Windows APO input-format decoding to the internal Float32 domain.
// This is deliberately independent of ReaStream: transport remains Float32 and unchanged.
#pragma once
#include "mb_core.h"

namespace mb {

enum class AudioSampleEncoding : uint8_t {
    UnsignedPcm8,
    SignedPcm,
    IeeeFloat
};

struct AudioSampleFormat {
    AudioSampleEncoding encoding = AudioSampleEncoding::IeeeFloat;
    uint16_t containerBits = 32;
    uint16_t validBits = 32;
    uint16_t channels = 1;
    uint16_t blockAlign = 4;
    uint32_t sampleRate = 48000;
    uint32_t channelMask = 0;
};

inline bool IsSupportedAudioSampleFormat(const AudioSampleFormat& f) {
    if (f.channels == 0 || f.channels > kMaxChannels ||
        f.sampleRate < kMinRate || f.sampleRate > kMaxRate) return false;
    if (f.containerBits == 0 || (f.containerBits % 8) != 0 ||
        f.blockAlign != f.channels * (f.containerBits / 8)) return false;

    switch (f.encoding) {
    case AudioSampleEncoding::UnsignedPcm8:
        return f.containerBits == 8 && f.validBits == 8;
    case AudioSampleEncoding::SignedPcm:
        return (f.containerBits == 16 || f.containerBits == 24 || f.containerBits == 32) &&
               f.validBits >= 8 && f.validBits <= f.containerBits;
    case AudioSampleEncoding::IeeeFloat:
        return (f.containerBits == 32 || f.containerBits == 64) &&
               f.validBits == f.containerBits;
    default:
        return false;
    }
}

inline float DecodeAudioSample(const uint8_t* p, const AudioSampleFormat& f) {
    if (!p) return 0.0f;
    if (f.encoding == AudioSampleEncoding::UnsignedPcm8) {
        return Sanitize((static_cast<int>(p[0]) - 128) / 128.0f);
    }
    if (f.encoding == AudioSampleEncoding::IeeeFloat) {
        if (f.containerBits == 32) {
            float value = 0.0f;
            std::memcpy(&value, p, sizeof(value));
            return Sanitize(value);
        }
        double value = 0.0;
        std::memcpy(&value, p, sizeof(value));
        if (!std::isfinite(value)) return 0.0f;
        if (value > 1.0) value = 1.0;
        if (value < -1.0) value = -1.0;
        return static_cast<float>(value);
    }

    int64_t value = 0;
    if (f.containerBits == 16) {
        int16_t sample = 0;
        std::memcpy(&sample, p, sizeof(sample));
        value = sample;
    } else if (f.containerBits == 24) {
        uint32_t raw = static_cast<uint32_t>(p[0]) |
                       (static_cast<uint32_t>(p[1]) << 8) |
                       (static_cast<uint32_t>(p[2]) << 16);
        if (raw & 0x00800000u) raw |= 0xFF000000u;
        value = static_cast<int32_t>(raw);
    } else if (f.containerBits == 32) {
        int32_t sample = 0;
        std::memcpy(&sample, p, sizeof(sample));
        value = sample;
    } else {
        return 0.0f;
    }

    // WAVEFORMATEXTENSIBLE valid bits are left-aligned in the container.
    // MSVC performs arithmetic right shift for signed negative integers.
    if (f.validBits < f.containerBits)
        value >>= (f.containerBits - f.validBits);
    const double scale = std::ldexp(1.0, static_cast<int>(f.validBits) - 1);
    return Sanitize(static_cast<float>(static_cast<double>(value) / scale));
}

inline bool DecodeInterleavedToFloat(const uint8_t* source, size_t sourceBytes,
                                     const AudioSampleFormat& format, size_t frames,
                                     float* destination, size_t destinationSamples) {
    if (!source || !destination || !IsSupportedAudioSampleFormat(format)) return false;
    const size_t samples = frames * static_cast<size_t>(format.channels);
    const size_t requiredBytes = frames * static_cast<size_t>(format.blockAlign);
    if (samples > destinationSamples || requiredBytes > sourceBytes) return false;

    const size_t bytesPerSample = format.containerBits / 8;
    for (size_t i = 0; i < samples; ++i)
        destination[i] = DecodeAudioSample(source + i * bytesPerSample, format);
    return true;
}

} // namespace mb
