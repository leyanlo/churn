#pragma once
#include <AudioToolbox/AudioToolbox.h>

AudioConverterRef _Nullable OpenLossless(const uint8_t * _Nonnull cookie);
bool DecodeLossless(AudioConverterRef _Nonnull converter, const void * _Nonnull bytes,
                    UInt32 size, void * _Nonnull stereo);
