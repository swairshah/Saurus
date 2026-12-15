// AudioServerPlugIn. A virtual microphone and a virtual speaker each have
// an opposite-direction hidden device used by the server. No files, sockets,
// user data or physical devices are accessed by the driver.
#include <CoreAudio/AudioServerPlugIn.h>
#include <mach/mach_time.h>
#include <pthread.h>
#include "AudioRing.h"
#include "Devices.h"

typedef AudioServerPlugInDriverRef Driver;
typedef AudioObjectID ID;
typedef AudioServerPlugInClientInfo Client;
typedef AudioObjectPropertyAddress Address;
typedef AudioServerPlugInIOCycleInfo Cycle;
enum { plugin = kAudioObjectPlugInObject, dev = 2, stream = dev + deviceCount,
       limit = stream + deviceCount, period = 16384 };
static AudioServerPlugInDriverInterface methods;
static AudioServerPlugInDriverInterface *driver = &methods;
static AudioServerPlugInHostRef host;
static _Atomic UInt32 references;
static pthread_mutex_t control = PTHREAD_MUTEX_INITIALIZER;
static struct {
    _Atomic UInt32 clients;
    _Atomic bool active;
    _Atomic UInt64 epoch, seed;
    double ticksPerPeriod;
} devices[deviceCount];
static AudioRing pipes[2];
static bool isDevice(ID id) { return id >= dev && id < stream; }
static bool isInput(unsigned i) { return i == micInput || i == speakerTap; }

static ULONG retain(void *self) {
    return atomic_fetch_add(&references, 1) + 1;
}
static ULONG release(void *self) {
    UInt32 n = atomic_load(&references);
    while (n && !atomic_compare_exchange_weak(&references, &n, n - 1)) {}
    return n ? n - 1 : 0;
}
__attribute__((visibility("default")))
void *SaurusAudioFactory(CFAllocatorRef allocator, CFUUIDRef type) {
    if (!type || !CFEqual(type, kAudioServerPlugInTypeUUID)) return NULL;
    retain(&driver);
    return &driver;
}
static HRESULT query(void *self, REFIID iid, LPVOID *out) {
    if (!out) return E_POINTER;
    *out = NULL;
    CFUUIDRef uuid = CFUUIDCreateFromUUIDBytes(NULL, iid);
    bool supported = CFEqual(uuid, IUnknownUUID) || CFEqual(uuid, kAudioServerPlugInDriverInterfaceUUID);
    CFRelease(uuid);
    if (!supported || self != &driver) return E_NOINTERFACE;
    retain(self);
    *out = self;
    return S_OK;
}
static OSStatus initialize(Driver self, AudioServerPlugInHostRef h) {
    host = h;
    mach_timebase_info_data_t base;
    mach_timebase_info(&base);
    double frequency = 1.e9 * base.denom / base.numer;
    for (unsigned i = 0; i < deviceCount; i++) {
        devices[i].active = true;
        devices[i].epoch = mach_absolute_time();
        devices[i].seed = 1;
        devices[i].ticksPerPeriod = frequency * period / floatFormat(i).mSampleRate;
    }
    return noErr;
}
static OSStatus create(Driver self, CFDictionaryRef description, const Client *client, ID *id) {
    return kAudioHardwareUnsupportedOperationError;
}
static OSStatus destroy(Driver self, ID id) {
    return kAudioHardwareUnsupportedOperationError;
}
static OSStatus clientChange(Driver self, ID id, const Client *client) {
    return isDevice(id) ? noErr : kAudioHardwareBadDeviceError;
}
static OSStatus configuration(Driver self, ID id, UInt64 action, void *info) {
    return kAudioHardwareUnsupportedOperationError;
}
static CFStringRef name(unsigned i) {
    switch (i) {
        case micInput: return CFSTR("Saurus Microphone");
        case micFeed: return CFSTR("Saurus Microphone Feed");
        case speakerOutput: return CFSTR("Saurus Speaker");
        default: return CFSTR("Saurus Speaker Tap");
    }
}

static OSStatus publish(UInt32 bytes, const void *value, UInt32 cap, UInt32 *size, void *out) {
    if (out && cap < bytes) return kAudioHardwareBadPropertySizeError;
    *size = bytes;
    if (out && bytes) memcpy(out, value, bytes);
    return noErr;
}
// One dispatch table for enumeration, sizes and reads. Strings are immortal
// CFSTR constants. List queries accept a partial array of complete objects.
static OSStatus property(ID id, const Address *a, UInt32 qsize, const void *q,
                         UInt32 cap, UInt32 *size, void *out) {
    if (!a || !size || id < plugin || id >= limit) return kAudioHardwareBadObjectError;
    *size = 0;
    if (a->mElement != kAudioObjectPropertyElementMain) return kAudioHardwareUnknownPropertyError;
    unsigned i = id == plugin ? 0 : (id - dev) % deviceCount;
    bool input = isInput(i);
    bool scoped = a->mScope == (input ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput);
    bool global = a->mScope == kAudioObjectPropertyScopeGlobal;
    bool hidden = i == micFeed || i == speakerTap;
    AudioStreamBasicDescription format = floatFormat(i);
    Float64 rate = format.mSampleRate;
    AudioValueRange range = {rate, rate};
    ID list[] = {dev, dev+1, dev+2, dev+3};
    UInt32 sel = a->mSelector;
#define VALUE(v) return publish(sizeof(v), &(v), cap, size, out)
#define WORD(v) do { UInt32 word = (v); VALUE(word); } while (0)
#define STRING(v) do { CFStringRef string = (v); VALUE(string); } while (0)
    switch (sel) {
        case kAudioObjectPropertyBaseClass: WORD(kAudioObjectClassID);
        case kAudioObjectPropertyClass:
            WORD(id == plugin ? kAudioPlugInClassID : isDevice(id) ? kAudioDeviceClassID : kAudioStreamClassID);
        case kAudioObjectPropertyOwner:
            WORD(id == plugin ? kAudioObjectUnknown : isDevice(id) ? plugin : dev + i);
        case kAudioObjectPropertyName: STRING(id == plugin ? CFSTR("Saurus Audio") : name(i));
        case kAudioObjectPropertyManufacturer: STRING(CFSTR("Saurus"));
        case kAudioObjectPropertyOwnedObjects:
            if (id == plugin) {
                UInt32 n = out && cap < sizeof(list) ? cap / sizeof(ID) : deviceCount;
                return publish(n * sizeof(ID), list, cap, size, out);
            }
            if (isDevice(id) && (scoped || global) && (!out || cap >= sizeof(ID))) WORD(stream + i);
            return noErr;
        case kAudioObjectPropertyControlList:
            if (isDevice(id)) return noErr;
            break;
    }
    if (id == plugin) {
        switch (sel) {
            case kAudioPlugInPropertyBundleID: STRING(CFSTR("local.saurus.audio"));
            case kAudioPlugInPropertyResourceBundle: STRING(CFSTR(""));
            case kAudioPlugInPropertyDeviceList:
                return publish(out && cap < sizeof(list) ? (cap / sizeof(ID))*sizeof(ID) : sizeof(list), list, cap, size, out);
            case kAudioPlugInPropertyBoxList:
            case kAudioPlugInPropertyClockDeviceList: return noErr;
            case kAudioPlugInPropertyTranslateUIDToDevice:
            case kAudioPlugInPropertyTranslateUIDToBox:
            case kAudioPlugInPropertyTranslateUIDToClockDevice: {
                ID result = kAudioObjectUnknown;
                if (out) {
                    if (qsize != sizeof(CFStringRef) || !q) return kAudioHardwareBadPropertySizeError;
                    CFStringRef uid = *(const CFStringRef *)q;
                    if (!uid || CFGetTypeID(uid) != CFStringGetTypeID()) return kAudioHardwareIllegalOperationError;
                    if (sel == kAudioPlugInPropertyTranslateUIDToDevice)
                        for (int j = 0; j < deviceCount; j++)
                            if (CFEqual(uid, deviceUID(j))) result = dev + j;
                }
                VALUE(result);
            }
        }
    } else if (isDevice(id)) {
        switch (sel) {
            case kAudioObjectPropertyModelName: STRING(name(i));
            case kAudioDevicePropertyDeviceUID:
            case kAudioDevicePropertyModelUID: STRING(deviceUID(i));
            case kAudioDevicePropertyTransportType: WORD(kAudioDeviceTransportTypeVirtual);
            case kAudioDevicePropertyRelatedDevices:
                if (out && cap < sizeof(ID)) return noErr;
                WORD(id);
            case kAudioDevicePropertyClockDomain: WORD(0);
            case kAudioDevicePropertyDeviceIsAlive:
            case kAudioDevicePropertyClockIsStable: WORD(1);
            case kAudioDevicePropertyDeviceIsRunning: WORD(devices[i].clients != 0);
            case kAudioDevicePropertyDeviceCanBeDefaultDevice: WORD(scoped && !hidden);
            case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice: WORD(scoped && !input && !hidden);
            case kAudioDevicePropertyLatency:
            case kAudioDevicePropertySafetyOffset: WORD(0);
            case kAudioDevicePropertyStreams:
                if ((!scoped && !global) || (out && cap < sizeof(ID))) return noErr;
                WORD(stream + i);
            case kAudioDevicePropertyNominalSampleRate: VALUE(rate);
            case kAudioDevicePropertyAvailableNominalSampleRates: VALUE(range);
            case kAudioDevicePropertyIsHidden: WORD(hidden);
            case kAudioDevicePropertyPreferredChannelsForStereo: {
                if (!scoped || format.mChannelsPerFrame != 2) break;
                UInt32 channels[2] = {1, 2};
                VALUE(channels);
            }
            case kAudioDevicePropertyPreferredChannelLayout: {
                if (!scoped) break;
                AudioChannelLayout layout = {0};
                layout.mChannelLayoutTag = format.mChannelsPerFrame == 2 ?
                    kAudioChannelLayoutTag_Stereo : kAudioChannelLayoutTag_Mono;
                return publish(offsetof(AudioChannelLayout, mChannelDescriptions), &layout, cap, size, out);
            }
            case kAudioDevicePropertyZeroTimeStampPeriod: WORD(period);
            case kAudioDevicePropertyClockAlgorithm: WORD(kAudioDeviceClockAlgorithmRaw);
        }
    } else {
        switch (sel) {
            case kAudioStreamPropertyIsActive: WORD(devices[i].active);
            case kAudioStreamPropertyDirection: WORD(input);
            case kAudioStreamPropertyTerminalType:
                WORD(hidden ? kAudioStreamTerminalTypeLine :
                    input ? kAudioStreamTerminalTypeMicrophone : kAudioStreamTerminalTypeSpeaker);
            case kAudioStreamPropertyStartingChannel: WORD(1);
            case kAudioStreamPropertyLatency: WORD(0);
            case kAudioStreamPropertyVirtualFormat:
            case kAudioStreamPropertyPhysicalFormat: VALUE(format);
            case kAudioStreamPropertyAvailableVirtualFormats:
            case kAudioStreamPropertyAvailablePhysicalFormats: {
                AudioStreamRangedDescription desc = {format, range};
                VALUE(desc);
            }
        }
    }
#undef STRING
#undef WORD
#undef VALUE
    return kAudioHardwareUnknownPropertyError;
}

static Boolean has(Driver self, ID id, pid_t pid, const Address *a) {
    UInt32 size;
    return property(id, a, 0, NULL, 0, &size, NULL) == noErr;
}
static OSStatus writable(Driver self, ID id, pid_t pid, const Address *a, Boolean *out) {
    if (!out) return kAudioHardwareIllegalOperationError;
    if (!has(self, id, pid, a)) return kAudioHardwareUnknownPropertyError;
    *out = id >= stream && a->mSelector == kAudioStreamPropertyIsActive;
    return noErr;
}
static OSStatus sizeOf(Driver self, ID id, pid_t pid, const Address *a,
                       UInt32 qsize, const void *q, UInt32 *size) {
    return property(id, a, qsize, q, 0, size, NULL);
}
static OSStatus get(Driver self, ID id, pid_t pid, const Address *a, UInt32 qsize,
                    const void *q, UInt32 cap, UInt32 *size, void *out) {
    if (cap && !out) return kAudioHardwareIllegalOperationError;
    return property(id, a, qsize, q, cap, size, out);
}
static OSStatus set(Driver self, ID id, pid_t pid, const Address *a, UInt32 qsize,
                    const void *q, UInt32 size, const void *data) {
    Boolean canWrite;
    OSStatus err = writable(self, id, pid, a, &canWrite);
    if (err) return err;
    if (!canWrite) return kAudioHardwareUnsupportedOperationError;
    if (!data || size != sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
    bool active = *(const UInt32 *)data != 0;
    if (atomic_exchange(&devices[id-stream].active, active) != active && host)
        host->PropertiesChanged(host, id, 1, a);
    return noErr;
}

static OSStatus start(Driver self, ID id, UInt32 client) {
    if (!isDevice(id)) return kAudioHardwareBadDeviceError;
    unsigned i = id - dev;
    pthread_mutex_lock(&control);
    if (!devices[i].clients) {
        if (isInput(i)) discard(&pipes[i / 2]);
        devices[i].epoch = mach_absolute_time();
        devices[i].seed++;
    }
    devices[i].clients++;
    pthread_mutex_unlock(&control);
    return noErr;
}
static OSStatus stop(Driver self, ID id, UInt32 client) {
    if (!isDevice(id)) return kAudioHardwareBadDeviceError;
    unsigned i = id - dev;
    pthread_mutex_lock(&control);
    bool running = devices[i].clients != 0;
    if (running) devices[i].clients--;
    pthread_mutex_unlock(&control);
    return running ? noErr : kAudioHardwareIllegalOperationError;
}
static OSStatus stamp(Driver self, ID id, UInt32 client, Float64 *sampleTime,
                      UInt64 *hostTime, UInt64 *seed) {
    if (!isDevice(id)) return kAudioHardwareBadDeviceError;
    unsigned i = id - dev;
    UInt64 epoch = devices[i].epoch;
    double ticks = devices[i].ticksPerPeriod;
    UInt64 periods = (UInt64)((mach_absolute_time() - epoch) / ticks);
    *sampleTime = (double)periods * period;
    *hostTime = epoch + (UInt64)(periods * ticks);
    *seed = devices[i].seed;
    return noErr;
}
static OSStatus willDo(Driver self, ID id, UInt32 client, UInt32 op, Boolean *doIt, Boolean *inPlace) {
    if (!isDevice(id)) return kAudioHardwareBadDeviceError;
    *doIt = op == (isInput(id-dev) ? kAudioServerPlugInIOOperationReadInput : kAudioServerPlugInIOOperationWriteMix);
    *inPlace = true;
    return noErr;
}
static OSStatus boundary(Driver self, ID id, UInt32 client, UInt32 op, UInt32 frames, const Cycle *cycle) {
    return isDevice(id) ? noErr : kAudioHardwareBadDeviceError;
}
static OSStatus io(Driver self, ID id, ID sid, UInt32 client, UInt32 op,
                   UInt32 frames, const Cycle *cycle, void *buffer, void *secondary) {
    if (!isDevice(id)) return kAudioHardwareBadDeviceError;
    unsigned i = id - dev;
    if (sid != stream + i || !buffer || frames > UINT32_MAX / 2)
        return kAudioHardwareIllegalOperationError;
    UInt32 count = frames * (i < speakerOutput ? 1 : 2);
    AudioRing *ring = &pipes[i / 2];
    if (isInput(i) && op == kAudioServerPlugInIOOperationReadInput) {
        if (devices[i].active) play(ring, buffer, count);
        else {
            discard(ring);
            memset(buffer, 0, count * sizeof(float));
        }
    } else if (!isInput(i) && op == kAudioServerPlugInIOOperationWriteMix) {
        if (devices[i].active && devices[i^1].clients && devices[i^1].active)
            produce(ring, buffer, count);
    } else return kAudioHardwareUnsupportedOperationError;
    return noErr;
}

static AudioServerPlugInDriverInterface methods = {
    .QueryInterface = query, .AddRef = retain, .Release = release, .Initialize = initialize,
    .CreateDevice = create, .DestroyDevice = destroy, .AddDeviceClient = clientChange,
    .RemoveDeviceClient = clientChange, .PerformDeviceConfigurationChange = configuration,
    .AbortDeviceConfigurationChange = configuration, .HasProperty = has,
    .IsPropertySettable = writable, .GetPropertyDataSize = sizeOf, .GetPropertyData = get,
    .SetPropertyData = set, .StartIO = start, .StopIO = stop, .GetZeroTimeStamp = stamp,
    .WillDoIOOperation = willDo, .BeginIOOperation = boundary, .DoIOOperation = io,
    .EndIOOperation = boundary
};
