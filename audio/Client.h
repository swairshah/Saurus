#pragma once
#include <CoreAudio/CoreAudio.h>
#include <math.h>
#include "AudioRing.h"
#include "Devices.h"

// Shared by the server's HAL client and the in-process driver test. Audio
// callbacks only touch C-owned storage. Never retain caller buffers.
typedef struct {
    AudioRing ring;
    AudioDeviceID id;
    AudioDeviceIOProcID proc;
    bool mic;
    _Atomic bool failed;
} AudioEndpoint;

static inline OSStatus audioCycle(AudioObjectID id, const AudioTimeStamp *now,
    const AudioBufferList *input, const AudioTimeStamp *it, AudioBufferList *output,
    const AudioTimeStamp *ot, void *client) {
    AudioEndpoint *endpoint = client;
    const AudioBufferList *buffers = endpoint->mic ? output : input;
    UInt32 channels = endpoint->mic ? 1 : 2;
    if (!buffers || buffers->mNumberBuffers != 1 ||
        buffers->mBuffers[0].mNumberChannels != channels ||
        buffers->mBuffers[0].mDataByteSize % (sizeof(float) * channels) ||
        !buffers->mBuffers[0].mData) {
        endpoint->failed = true;
        return noErr;
    }
    float *samples = buffers->mBuffers[0].mData;
    uint32_t count = buffers->mBuffers[0].mDataByteSize / sizeof(float);
    if (endpoint->mic) play(&endpoint->ring, samples, count);
    else produce(&endpoint->ring, samples, count);
    return noErr;
}

// Go passes interleaved signed 16-bit little-endian PCM. macOS supports
// little-endian hosts only. Convert in small chunks away from the I/O thread.
static inline int transferPCM(AudioEndpoint *e, void *pcm, int bytes) {
    if (e->failed || bytes < 0 || bytes % (e->mic ? 2 : 4)) return -1;
    float temp[1920];
    uint32_t count = bytes / sizeof(int16_t);
    if (count > 1920) count = 1920;
    if (e->mic) {
        for (uint32_t i = 0; i < count; i++) {
            int16_t sample;
            memcpy(&sample, (char *)pcm + 2*i, 2);
            temp[i] = sample * (1.f/32768);
        }
        count = produce(&e->ring, temp, count);
    } else {
        count = consume(&e->ring, temp, count);
        for (uint32_t i = 0; i < count; i++) {
            float f = temp[i] * 32768;
            int16_t sample = !isfinite(f) ? 0 : f <= -32768 ? -32768 : f >= 32767 ? 32767 : (int16_t)lrintf(f);
            memcpy((char *)pcm + 2*i, &sample, 2);
        }
    }
    return (int)count * sizeof(int16_t);
}
