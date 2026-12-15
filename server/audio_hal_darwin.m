//go:build darwin && cgo

#import <AVFoundation/AVFoundation.h>
#include "../audio/Client.h"

// The command can also be invoked as a standalone helper from a terminal.
__attribute__((used, section("__TEXT,__info_plist")))
static const char info[] =
    "<?xml version=\"1.0\" encoding=\"UTF-8\"?>"
    "<plist version=\"1.0\"><dict>"
    "<key>CFBundleIdentifier</key><string>local.saurus.server</string>"
    "<key>CFBundleName</key><string>Saurus Server</string>"
    "<key>NSMicrophoneUsageDescription</key><string>"
    "Receive audio from Saurus Speaker when you request a recording."
    "</string></dict></plist>";

static bool getValue(AudioObjectID device, UInt32 key, UInt32 scope, UInt32 size, void *out) {
    AudioObjectPropertyAddress address = {key, scope, kAudioObjectPropertyElementMain};
    UInt32 actual = size;
    return AudioObjectGetPropertyData(device, &address, 0, NULL, &actual, out) == noErr && size == actual;
}

// Lookup by exact virtual UID, then validate direction, transport, visibility
// and format. Never ask Core Audio for a default input or output.
static AudioDeviceID lookup(unsigned index) {
    CFStringRef uid = deviceUID(index);
    AudioObjectPropertyAddress address = {kAudioHardwarePropertyTranslateUIDToDevice,
        kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    AudioDeviceID id = kAudioObjectUnknown;
    UInt32 size = sizeof(id);
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &address, sizeof(uid), &uid,
                                   &size, &id) || !id) return 0;
    UInt32 global = kAudioObjectPropertyScopeGlobal, transport, hidden, alive;
    if (!getValue(id, kAudioDevicePropertyTransportType, global, sizeof(transport), &transport) ||
        transport != kAudioDeviceTransportTypeVirtual ||
        !getValue(id, kAudioDevicePropertyIsHidden, global, sizeof(hidden), &hidden) ||
        !!hidden != (index == micFeed || index == speakerTap) ||
        !getValue(id, kAudioDevicePropertyDeviceIsAlive, global, sizeof(alive), &alive) || !alive) return 0;
    CFStringRef actual = NULL;
    if (!getValue(id, kAudioDevicePropertyDeviceUID, global, sizeof(actual), &actual) || !actual) return 0;
    bool match = CFEqual(uid, actual);
    CFRelease(actual);
    if (!match) return 0;
    UInt32 scope = index == micFeed || index == speakerOutput ?
        kAudioObjectPropertyScopeOutput : kAudioObjectPropertyScopeInput;
    AudioStreamBasicDescription f, expected = floatFormat(index);
    if (!getValue(id, kAudioDevicePropertyStreamFormat, scope, sizeof(f), &f) ||
        f.mSampleRate != expected.mSampleRate || f.mFormatID != expected.mFormatID ||
        f.mChannelsPerFrame != expected.mChannelsPerFrame ||
        f.mBytesPerFrame != expected.mBytesPerFrame || f.mBitsPerChannel != 32 ||
        !(f.mFormatFlags & kAudioFormatFlagIsFloat) ||
        (f.mFormatFlags & (kAudioFormatFlagIsBigEndian | kAudioFormatFlagIsNonInterleaved))) return 0;
    return id;
}

static bool authorized(void) {
    @autoreleasepool {
        return [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio] == AVAuthorizationStatusAuthorized;
    }
}
int saurusRequestAccess(void) {
    @autoreleasepool {
        dispatch_semaphore_t ready = dispatch_semaphore_create(0);
        [AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio completionHandler:^(BOOL ok) {
            dispatch_semaphore_signal(ready);
        }];
        dispatch_semaphore_wait(ready, DISPATCH_TIME_FOREVER);
        dispatch_release(ready);
        return authorized();
    }
}
int saurusAudioState(int mic) {
    AudioDeviceID id = lookup(mic ? micInput : speakerOutput);
    if (!id || !lookup(mic ? micFeed : speakerTap)) return -1;
    if (!mic && !authorized()) return -2;
    UInt32 running = 0;
    if (!getValue(id, kAudioDevicePropertyDeviceIsRunningSomewhere,
                  kAudioObjectPropertyScopeGlobal, sizeof(running), &running)) return -1;
    return running != 0;
}
void *saurusOpenAudio(int mic) {
    AudioDeviceID id = lookup(mic ? micFeed : speakerTap);
    if (!id || (!mic && !authorized())) return NULL;
    AudioEndpoint *e = calloc(1, sizeof(*e));
    if (!e) return NULL;
    e->id = id;
    e->mic = mic;
    if (AudioDeviceCreateIOProcID(id, audioCycle, e, &e->proc) != noErr) {
        free(e);
        return NULL;
    }
    if (AudioDeviceStart(id, e->proc) != noErr) {
        if (!AudioDeviceDestroyIOProcID(id, e->proc)) free(e);
        return NULL;
    }
    return e;
}
void saurusCloseAudio(void *handle) {
    AudioEndpoint *e = handle;
    AudioDeviceStop(e->id, e->proc);
    if (!AudioDeviceDestroyIOProcID(e->id, e->proc)) free(e);
}
int saurusAudioPending(void *handle) {
    AudioEndpoint *e = handle;
    return e->failed ? -1 : (int)buffered(&e->ring);
}
int saurusTransferAudio(void *handle, void *pcm, int size) {
    return transferPCM(handle, pcm, size);
}
