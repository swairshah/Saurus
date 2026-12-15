#pragma once
#include <CoreAudio/AudioHardwareBase.h>
#include <CoreFoundation/CoreFoundation.h>

enum { micInput, micFeed, speakerOutput, speakerTap, deviceCount };
static inline CFStringRef deviceUID(unsigned i) {
    switch (i) {
        case micInput: return CFSTR("local.saurus.Microphone");
        case micFeed: return CFSTR("local.saurus.MicrophoneFeed");
        case speakerOutput: return CFSTR("local.saurus.Speaker");
        case speakerTap: return CFSTR("local.saurus.SpeakerTap");
        default: return NULL;
    }
}
static inline AudioStreamBasicDescription floatFormat(unsigned i) {
    UInt32 channels = i < speakerOutput ? 1 : 2;
    return (AudioStreamBasicDescription) {
        .mSampleRate = channels == 1 ? 16000 : 48000,
        .mFormatID = kAudioFormatLinearPCM,
        .mFormatFlags = kAudioFormatFlagsNativeFloatPacked,
        .mBytesPerPacket = channels * sizeof(float),
        .mFramesPerPacket = 1,
        .mBytesPerFrame = channels * sizeof(float),
        .mChannelsPerFrame = channels,
        .mBitsPerChannel = 32
    };
}
