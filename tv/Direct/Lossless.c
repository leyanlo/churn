#include "Lossless.h"

// A Classic packet contains exactly 352 stereo frames. AudioToolbox needs the
// decompression cookie before the first packet, including for short ALAC frames.
enum { frames = 352, pcmSize = frames * 4 };

AudioConverterRef OpenLossless(const uint8_t *cookie) {
    AudioStreamBasicDescription source = {
        44100, kAudioFormatAppleLossless, kAppleLosslessFormatFlag_16BitSourceData,
        0, frames, 0, 2, 0, 0
    };
    AudioStreamBasicDescription target = {
        44100, kAudioFormatLinearPCM, kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
        4, 1, 4, 2, 16, 0
    };
    AudioConverterRef converter = NULL;
    if (AudioConverterNew(&source, &target, &converter) != noErr) return NULL;
    if (AudioConverterSetProperty(converter, kAudioConverterDecompressionMagicCookie, 24, cookie) != noErr) {
        AudioConverterDispose(converter);
        return NULL;
    }
    return converter;
}

typedef struct {
    AudioStreamPacketDescription description;
    const void *bytes;
} Packet;

static OSStatus supply(AudioConverterRef converter, UInt32 *count, AudioBufferList *buffers,
                       AudioStreamPacketDescription **description, void *context) {
    Packet *packet = context;
    if (!packet->bytes || !*count) {
        *count = 0;
        return noErr;
    }
    *count = 1;
    buffers->mNumberBuffers = 1;
    buffers->mBuffers[0] = (AudioBuffer){2, packet->description.mDataByteSize, (void *)packet->bytes};
    if (description) *description = &packet->description;
    packet->bytes = NULL;
    return noErr;
}

bool DecodeLossless(AudioConverterRef converter, const void *bytes, UInt32 size, void *stereo) {
    Packet packet = {{0, frames, size}, bytes};
    AudioBufferList output = {1, {{2, pcmSize, stereo}}};
    UInt32 count = frames;
    OSStatus result = AudioConverterFillComplexBuffer(converter, supply, &packet, &count, &output, NULL);
    if (result != noErr || count != frames) {
        AudioConverterReset(converter);
        return false;
    }
    return true;
}
