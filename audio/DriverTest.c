// Run only in our own process. No daemon registration or hardware access.
#include <CoreAudio/AudioServerPlugIn.h>
#include <assert.h>
#include <mach/mach_time.h>
#include <stdio.h>
#include "Devices.h"
#include "Client.h"

static AudioServerPlugInDriverRef driver;
#define call(fn, ...) ((*driver)->fn(driver, __VA_ARGS__))
static UInt32 changes;
static OSStatus changed(AudioServerPlugInHostRef h, AudioObjectID id, UInt32 n,
                        const AudioObjectPropertyAddress *a) {
    assert(a->mSelector == kAudioStreamPropertyIsActive && n == 1);
    changes += n;
    return noErr;
}
static void get(AudioObjectID id, UInt32 key, UInt32 cap, void *value) {
    AudioObjectPropertyAddress a = {key, kAudioObjectPropertyScopeGlobal, 0};
    UInt32 size;
    assert(call(HasProperty, id, 0, &a));
    assert(!call(GetPropertyDataSize, id, 0, &a, 0, NULL, &size) && size == cap);
    assert(!call(GetPropertyData, id, 0, &a, 0, NULL, cap, &size, value) && size == cap);
}
static AudioObjectID list[deviceCount], streams[deviceCount];
static void inspect(unsigned i) {
    AudioObjectID id = list[i], found;
    CFStringRef uid = deviceUID(i);
    AudioObjectPropertyAddress a = {kAudioPlugInPropertyTranslateUIDToDevice, kAudioObjectPropertyScopeGlobal, 0};
    UInt32 size, flag;
    assert(!call(GetPropertyData, kAudioObjectPlugInObject, 0, &a, sizeof(uid), &uid,
                 sizeof(found), &size, &found) && found == id);
    get(id, kAudioDevicePropertyIsHidden, sizeof(flag), &flag);
    assert(flag == (i == speakerTap || i == micFeed));
    get(id, kAudioDevicePropertyStreams, sizeof(AudioObjectID), &streams[i]);
    get(streams[i], kAudioStreamPropertyDirection, sizeof(flag), &flag);
    assert(flag == (i == micInput || i == speakerTap));
    AudioStreamBasicDescription format, expected = floatFormat(i);
    get(streams[i], kAudioStreamPropertyPhysicalFormat, sizeof(format), &format);
    assert(!memcmp(&format, &expected, sizeof(format)));
    a.mSelector = kAudioStreamPropertyIsActive;
    for (flag = 0; flag <= 1; flag++) {
        assert(!call(SetPropertyData, streams[i], 0, &a, 0, NULL, sizeof(flag), &flag));
        UInt32 value;
        get(streams[i], a.mSelector, sizeof(value), &value);
        assert(value == flag);
    }
    assert(call(GetPropertyData, streams[i], 0, &a, 0, NULL, 1, &size, &flag) == kAudioHardwareBadPropertySizeError);
}
static void transfer(unsigned index, UInt32 op, float *samples, UInt32 frames) {
    Boolean supported, inPlace;
    AudioObjectID id = list[index];
    AudioServerPlugInIOCycleInfo cycle = {0};
    assert(!call(WillDoIOOperation, id, 0, op, &supported, &inPlace) && supported && inPlace);
    assert(!call(BeginIOOperation, id, 0, op, frames, &cycle));
    assert(!call(DoIOOperation, id, streams[index], 0, op, frames, &cycle, samples, NULL));
    assert(!call(EndIOOperation, id, 0, op, frames, &cycle));
}
static void checkPair(unsigned writer, unsigned reader) {
    UInt32 channels = floatFormat(writer).mChannelsPerFrame;
    UInt32 write = kAudioServerPlugInIOOperationWriteMix, read = kAudioServerPlugInIOOperationReadInput;
    float data[2048], out[2048], silent[2048] = {0};
    for (int i = 0; i < 2048; i++) data[i] = (i - 1024) / 1024.f;
    assert(!call(StartIO, list[writer], 0));
    transfer(writer, write, data, 512);
    assert(!call(StartIO, list[reader], 0));
    transfer(reader, read, out, 512);
    assert(!memcmp(out, silent, 512 * channels * sizeof(float)));
    UInt64 hostTime, seed, nextSeed;
    Float64 sampleTime;
    assert(!call(GetZeroTimeStamp, list[reader], 0, &sampleTime, &hostTime, &seed));
    assert(hostTime <= mach_absolute_time() && seed > 0 && sampleTime >= 0);
    assert(!call(StartIO, list[reader], 1));
    for (UInt32 i = 1; i <= 4096; i++) {
        UInt32 frames = 1 + (i * 17) % 1023;
        transfer(writer, write, data, frames);
        transfer(reader, read, out, frames + 1);
        assert(!memcmp(out, data, frames * channels * sizeof(float)));
        assert(!memcmp(out + frames * channels, silent, channels * sizeof(float)));
    }
    transfer(writer, write, data, 512);
    assert(!call(StopIO, list[reader], 1));
    assert(!call(StopIO, list[reader], 0));
    assert(!call(StartIO, list[reader], 0));
    assert(!call(GetZeroTimeStamp, list[reader], 0, &sampleTime, &hostTime, &nextSeed) && nextSeed != seed);
    transfer(reader, read, out, 512);
    assert(!memcmp(out, silent, 512 * channels * sizeof(float)));
    assert(!call(StopIO, list[reader], 0));
    assert(!call(StopIO, list[writer], 0));
    assert(call(StopIO, list[writer], 0) != noErr);
}
static void serverCycle(bool mic) {
    AudioEndpoint e = {.mic = mic};
    unsigned writer = mic ? micFeed : speakerOutput;
    unsigned reader = mic ? micInput : speakerTap;
    unsigned channels = mic ? 1 : 2;
    float floats[1920] = {0};
    int16_t samples[1920], received[1920];
    AudioBufferList buffers = {.mNumberBuffers=1, .mBuffers={{channels, sizeof(floats), floats}}};
    assert(!call(StartIO, list[reader], 0));
    assert(!call(StartIO, list[writer], 0));
    for (int index = 0; index < 40; index++) {
        for (int j=0; j<1920; j++) samples[j]=(int16_t)(index*1920+j);
        if (mic) {
            assert(transferPCM(&e, samples, sizeof(samples)) == sizeof(samples));
            assert(!audioCycle(0,NULL,NULL,NULL,&buffers,NULL,&e));
        } else {
            for (int j=0; j<1920; j++) floats[j] = samples[j] / 32768.f;
        }
        transfer(writer, kAudioServerPlugInIOOperationWriteMix, floats, 1920/channels);
        memset(floats, 0, sizeof(floats));
        transfer(reader, kAudioServerPlugInIOOperationReadInput, floats, 1920/channels);
        if (mic) {
            for (int j=0; j<1920; j++) received[j] = (int16_t)(floats[j] * 32768);
        } else {
            assert(!audioCycle(0,NULL,&buffers,NULL,NULL,NULL,&e));
            assert(transferPCM(&e, received, sizeof(received)) == sizeof(received));
        }
        assert(!memcmp(samples,received,sizeof(samples)));
        assert(buffered(&e.ring) == 0 && !e.failed);
    }
    assert(!call(StopIO, list[writer], 0));
    assert(!call(StopIO, list[reader], 0));
    assert(transferPCM(&e, samples, 1) < 0);
}
int main(int argc, char **argv) {
    assert(argc == 2);
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (UInt8 *)argv[1], strlen(argv[1]), true);
    CFPlugInRef bundle = CFPlugInCreate(NULL, url);
    assert(bundle);
    CFArrayRef ids = CFPlugInFindFactoriesForPlugInTypeInPlugIn(kAudioServerPlugInTypeUUID, bundle);
    assert(ids && CFArrayGetCount(ids) == 1);
    AudioServerPlugInDriverRef instance = CFPlugInInstanceCreate(NULL, CFArrayGetValueAtIndex(ids, 0), kAudioServerPlugInTypeUUID);
    assert(instance);
    assert((*instance)->QueryInterface(instance, CFUUIDGetUUIDBytes(kAudioServerPlugInDriverInterfaceUUID), (void **)&driver) == S_OK);
    (*instance)->Release(instance);
    AudioServerPlugInHostInterface host = {.PropertiesChanged = changed};
    assert(!call(Initialize, &host));
    get(kAudioObjectPlugInObject, kAudioPlugInPropertyDeviceList, sizeof(list), list);
    for (unsigned i = 0; i < deviceCount; i++) inspect(i);
    assert(changes == deviceCount * 2);
    checkPair(micFeed, micInput);
    checkPair(speakerOutput, speakerTap);
    serverCycle(true);
    serverCycle(false);
    (*driver)->Release(driver);
    CFRelease(ids);
    CFRelease(bundle);
    CFRelease(url);
    puts("SaurusAudio: CFPlugIn, device discovery, formats, clocks, 8192 sample transfers, reconnect and every PCM16 value both ways passed.");
}
