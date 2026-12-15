// Windows-only compile/runtime smoke tests for the allocation-free PCM converter.
#include "platform/windows/audio_sample_converter.h"

#include <cmath>
#include <cstdint>

int main() {
    WAVEFORMATEX pcm{};
    pcm.wFormatTag = WAVE_FORMAT_PCM;
    pcm.nChannels = 1;
    pcm.nSamplesPerSec = 48000;
    pcm.wBitsPerSample = 16;
    pcm.nBlockAlign = 2;
    pcm.nAvgBytesPerSec = 96000;

    mb_audio::Format format{};
    if (!mb_audio::Describe(&pcm, format)) return 1;
    if (format.kind != mb_audio::SampleKind::PcmSigned || format.channels != 1) return 2;

    const int16_t input[] = {-32768, -16384, 0, 16384, 32767};
    float decoded[5]{};
    if (!mb_audio::Decode(input, decoded, 5, format)) return 3;
    if (std::fabs(decoded[0] + 1.0f) > 1e-6f || std::fabs(decoded[4] - 1.0f) < 1e-6f) return 4;

    int16_t encoded[5]{};
    if (!mb_audio::Encode(decoded, encoded, 5, format)) return 5;
    if (encoded[0] != input[0] || encoded[1] != input[1] ||
        encoded[2] != input[2] || encoded[3] != input[3] ||
        encoded[4] != input[4]) return 6;

    WAVEFORMATEX invalid = pcm;
    invalid.nBlockAlign = 4;
    if (mb_audio::Describe(&invalid, format)) return 7;
    return 0;
}
