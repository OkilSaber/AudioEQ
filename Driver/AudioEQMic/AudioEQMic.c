// AudioEQMic — AudioServerPlugIn exposing two loopback devices:
//   "AudioEQ Mic"       : input-only, visible. Apps record from it.
//   "AudioEQ Mic Feed"  : output-only, hidden. The AudioEQ app writes the boosted mic here.
// Both share one clock and one ring buffer, so whatever is written to Feed comes out of Mic.

#include <CoreAudio/AudioServerPlugIn.h>
#include <mach/mach_time.h>
#include <pthread.h>
#include <stdatomic.h>
#include <string.h>
#include <stdlib.h>

#pragma mark - Constants

enum {
    kObjectID_PlugIn      = kAudioObjectPlugInObject,
    kObjectID_Device_Mic  = 2,
    kObjectID_Stream_Mic  = 3,
    kObjectID_Device_Feed = 4,
    kObjectID_Stream_Feed = 5,
};

#define kChannels        2
#define kBytesPerFrame   (kChannels * sizeof(Float32))
#define kRingFrames      16384   // also the zero-timestamp period
#define kManufacturer    "AudioEQ"
#define kMicName         "AudioEQ Mic"
#define kFeedName        "AudioEQ Mic Feed"
#define kMicUID          "AudioEQMic_UID"
#define kFeedUID         "AudioEQMicFeed_UID"
#define kModelUID        "AudioEQMic_ModelUID"

static const Float64 kSampleRates[] = { 8000.0, 16000.0, 24000.0, 32000.0, 44100.0, 48000.0, 88200.0, 96000.0 };
#define kNumSampleRates (sizeof(kSampleRates) / sizeof(kSampleRates[0]))

#pragma mark - State

static pthread_mutex_t          gStateMutex = PTHREAD_MUTEX_INITIALIZER;
static pthread_mutex_t          gIOMutex    = PTHREAD_MUTEX_INITIALIZER;
static UInt32                   gRefCount   = 0;
static AudioServerPlugInHostRef gHost       = NULL;

static Float64 gSampleRate     = 48000.0;
static UInt64  gIORunningMic   = 0;
static UInt64  gIORunningFeed  = 0;
static Float64 gHostTicksPerFrame = 0.0;
static UInt64  gNumberTimeStamps  = 0;
static UInt64  gAnchorHostTime    = 0;

static Float32*       gRing = NULL;            // kRingFrames * kChannels
static _Atomic UInt64 gLastWriteEnd = 0;       // sample time just past the last frame written by Feed

#pragma mark - Helpers

static Boolean IsDevice(AudioObjectID o) { return o == kObjectID_Device_Mic || o == kObjectID_Device_Feed; }
static Boolean IsStream(AudioObjectID o) { return o == kObjectID_Stream_Mic || o == kObjectID_Stream_Feed; }
static Boolean IsMicSide(AudioObjectID o) { return o == kObjectID_Device_Mic || o == kObjectID_Stream_Mic; }
static AudioObjectID StreamOf(AudioObjectID dev) { return dev == kObjectID_Device_Mic ? kObjectID_Stream_Mic : kObjectID_Stream_Feed; }
static AudioObjectID DeviceOf(AudioObjectID st) { return st == kObjectID_Stream_Mic ? kObjectID_Device_Mic : kObjectID_Device_Feed; }

static void FillASBD(AudioStreamBasicDescription* d, Float64 rate) {
    d->mSampleRate       = rate;
    d->mFormatID         = kAudioFormatLinearPCM;
    d->mFormatFlags      = kAudioFormatFlagIsFloat | kAudioFormatFlagsNativeEndian | kAudioFormatFlagIsPacked;
    d->mBytesPerPacket   = kBytesPerFrame;
    d->mFramesPerPacket  = 1;
    d->mBytesPerFrame    = kBytesPerFrame;
    d->mChannelsPerFrame = kChannels;
    d->mBitsPerChannel   = 32;
    d->mReserved         = 0;
}

static Boolean IsSupportedRate(Float64 r) {
    for (UInt32 i = 0; i < kNumSampleRates; i++) if (kSampleRates[i] == r) return true;
    return false;
}

static void UpdateTicksPerFrame(void) {
    struct mach_timebase_info tb;
    mach_timebase_info(&tb);
    Float64 hostClockFrequency = ((Float64)tb.denom / (Float64)tb.numer) * 1000000000.0;
    gHostTicksPerFrame = hostClockFrequency / gSampleRate;
}

#define CHECK_SIZE(T) do { if (inDataSize < sizeof(T)) return kAudioHardwareBadPropertySizeError; *outDataSize = sizeof(T); } while (0)

#pragma mark - Forward declarations

static HRESULT  QueryInterface(void* inDriver, REFIID inUUID, LPVOID* outInterface);
static ULONG    AddRef(void* inDriver);
static ULONG    Release(void* inDriver);
static OSStatus Initialize(AudioServerPlugInDriverRef inDriver, AudioServerPlugInHostRef inHost);
static OSStatus CreateDevice(AudioServerPlugInDriverRef, CFDictionaryRef, const AudioServerPlugInClientInfo*, AudioObjectID*);
static OSStatus DestroyDevice(AudioServerPlugInDriverRef, AudioObjectID);
static OSStatus AddDeviceClient(AudioServerPlugInDriverRef, AudioObjectID, const AudioServerPlugInClientInfo*);
static OSStatus RemoveDeviceClient(AudioServerPlugInDriverRef, AudioObjectID, const AudioServerPlugInClientInfo*);
static OSStatus PerformDeviceConfigurationChange(AudioServerPlugInDriverRef, AudioObjectID, UInt64, void*);
static OSStatus AbortDeviceConfigurationChange(AudioServerPlugInDriverRef, AudioObjectID, UInt64, void*);
static Boolean  HasProperty(AudioServerPlugInDriverRef, AudioObjectID, pid_t, const AudioObjectPropertyAddress*);
static OSStatus IsPropertySettable(AudioServerPlugInDriverRef, AudioObjectID, pid_t, const AudioObjectPropertyAddress*, Boolean*);
static OSStatus GetPropertyDataSize(AudioServerPlugInDriverRef, AudioObjectID, pid_t, const AudioObjectPropertyAddress*, UInt32, const void*, UInt32*);
static OSStatus GetPropertyData(AudioServerPlugInDriverRef, AudioObjectID, pid_t, const AudioObjectPropertyAddress*, UInt32, const void*, UInt32, UInt32*, void*);
static OSStatus SetPropertyData(AudioServerPlugInDriverRef, AudioObjectID, pid_t, const AudioObjectPropertyAddress*, UInt32, const void*, UInt32, const void*);
static OSStatus StartIO(AudioServerPlugInDriverRef, AudioObjectID, UInt32);
static OSStatus StopIO(AudioServerPlugInDriverRef, AudioObjectID, UInt32);
static OSStatus GetZeroTimeStamp(AudioServerPlugInDriverRef, AudioObjectID, UInt32, Float64*, UInt64*, UInt64*);
static OSStatus WillDoIOOperation(AudioServerPlugInDriverRef, AudioObjectID, UInt32, UInt32, Boolean*, Boolean*);
static OSStatus BeginIOOperation(AudioServerPlugInDriverRef, AudioObjectID, UInt32, UInt32, UInt32, const AudioServerPlugInIOCycleInfo*);
static OSStatus DoIOOperation(AudioServerPlugInDriverRef, AudioObjectID, AudioObjectID, UInt32, UInt32, UInt32, const AudioServerPlugInIOCycleInfo*, void*, void*);
static OSStatus EndIOOperation(AudioServerPlugInDriverRef, AudioObjectID, UInt32, UInt32, UInt32, const AudioServerPlugInIOCycleInfo*);

static AudioServerPlugInDriverInterface gInterface = {
    NULL, QueryInterface, AddRef, Release, Initialize, CreateDevice, DestroyDevice,
    AddDeviceClient, RemoveDeviceClient, PerformDeviceConfigurationChange, AbortDeviceConfigurationChange,
    HasProperty, IsPropertySettable, GetPropertyDataSize, GetPropertyData, SetPropertyData,
    StartIO, StopIO, GetZeroTimeStamp, WillDoIOOperation, BeginIOOperation, DoIOOperation, EndIOOperation
};
static AudioServerPlugInDriverInterface* gInterfacePtr = &gInterface;
static AudioServerPlugInDriverRef gDriverRef = &gInterfacePtr;

#pragma mark - Factory

void* AudioEQMic_Create(CFAllocatorRef inAllocator, CFUUIDRef inRequestedTypeUUID);
void* AudioEQMic_Create(CFAllocatorRef inAllocator, CFUUIDRef inRequestedTypeUUID) {
    (void)inAllocator;
    if (CFEqual(inRequestedTypeUUID, kAudioServerPlugInTypeUUID)) return gDriverRef;
    return NULL;
}

#pragma mark - IUnknown

static HRESULT QueryInterface(void* inDriver, REFIID inUUID, LPVOID* outInterface) {
    if (inDriver != gDriverRef || outInterface == NULL) return kAudioHardwareBadObjectError;
    CFUUIDRef requested = CFUUIDCreateFromUUIDBytes(NULL, inUUID);
    HRESULT result = E_NOINTERFACE;
    if (CFEqual(requested, IUnknownUUID) || CFEqual(requested, kAudioServerPlugInDriverInterfaceUUID)) {
        pthread_mutex_lock(&gStateMutex);
        gRefCount++;
        pthread_mutex_unlock(&gStateMutex);
        *outInterface = gDriverRef;
        result = S_OK;
    }
    CFRelease(requested);
    return result;
}

static ULONG AddRef(void* inDriver) {
    if (inDriver != gDriverRef) return 0;
    pthread_mutex_lock(&gStateMutex);
    if (gRefCount < UINT32_MAX) gRefCount++;
    ULONG r = gRefCount;
    pthread_mutex_unlock(&gStateMutex);
    return r;
}

static ULONG Release(void* inDriver) {
    if (inDriver != gDriverRef) return 0;
    pthread_mutex_lock(&gStateMutex);
    if (gRefCount > 0) gRefCount--;
    ULONG r = gRefCount;
    pthread_mutex_unlock(&gStateMutex);
    return r;
}

#pragma mark - Basic operations

static OSStatus Initialize(AudioServerPlugInDriverRef inDriver, AudioServerPlugInHostRef inHost) {
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    gHost = inHost;
    gRing = calloc(kRingFrames * kChannels, sizeof(Float32));
    UpdateTicksPerFrame();
    return 0;
}

static OSStatus CreateDevice(AudioServerPlugInDriverRef d, CFDictionaryRef desc, const AudioServerPlugInClientInfo* ci, AudioObjectID* out) {
    (void)d; (void)desc; (void)ci; (void)out; return kAudioHardwareUnsupportedOperationError;
}
static OSStatus DestroyDevice(AudioServerPlugInDriverRef d, AudioObjectID dev) {
    (void)d; (void)dev; return kAudioHardwareUnsupportedOperationError;
}
static OSStatus AddDeviceClient(AudioServerPlugInDriverRef d, AudioObjectID dev, const AudioServerPlugInClientInfo* ci) {
    (void)ci; if (d != gDriverRef) return kAudioHardwareBadObjectError;
    return IsDevice(dev) ? 0 : kAudioHardwareBadObjectError;
}
static OSStatus RemoveDeviceClient(AudioServerPlugInDriverRef d, AudioObjectID dev, const AudioServerPlugInClientInfo* ci) {
    (void)ci; if (d != gDriverRef) return kAudioHardwareBadObjectError;
    return IsDevice(dev) ? 0 : kAudioHardwareBadObjectError;
}

static OSStatus PerformDeviceConfigurationChange(AudioServerPlugInDriverRef d, AudioObjectID dev, UInt64 action, void* info) {
    (void)info;
    if (d != gDriverRef) return kAudioHardwareBadObjectError;
    if (!IsDevice(dev)) return kAudioHardwareBadObjectError;
    Float64 rate = (Float64)action;
    if (!IsSupportedRate(rate)) return kAudioHardwareBadObjectError;
    pthread_mutex_lock(&gIOMutex);
    gSampleRate = rate;
    UpdateTicksPerFrame();
    pthread_mutex_unlock(&gIOMutex);
    return 0;
}

static OSStatus AbortDeviceConfigurationChange(AudioServerPlugInDriverRef d, AudioObjectID dev, UInt64 action, void* info) {
    (void)d; (void)dev; (void)action; (void)info; return 0;
}

#pragma mark - Properties

static Boolean HasProperty(AudioServerPlugInDriverRef d, AudioObjectID obj, pid_t pid, const AudioObjectPropertyAddress* a) {
    if (d != gDriverRef || a == NULL) return false;
    UInt32 size = 0;
    return GetPropertyDataSize(d, obj, pid, a, 0, NULL, &size) == 0;
}

static OSStatus IsPropertySettable(AudioServerPlugInDriverRef d, AudioObjectID obj, pid_t pid, const AudioObjectPropertyAddress* a, Boolean* out) {
    (void)pid;
    if (d != gDriverRef || a == NULL || out == NULL) return kAudioHardwareIllegalOperationError;
    if (!HasProperty(d, obj, pid, a)) return kAudioHardwareUnknownPropertyError;
    *out = false;
    if (IsDevice(obj) && a->mSelector == kAudioDevicePropertyNominalSampleRate) *out = true;
    if (IsStream(obj) && (a->mSelector == kAudioStreamPropertyVirtualFormat || a->mSelector == kAudioStreamPropertyPhysicalFormat)) *out = true;
    return 0;
}

// Returns the number of streams a device exposes in the given scope.
static UInt32 DeviceStreamCount(AudioObjectID dev, AudioObjectPropertyScope scope) {
    Boolean input = (dev == kObjectID_Device_Mic);
    if (scope == kAudioObjectPropertyScopeGlobal) return 1;
    if (scope == kAudioObjectPropertyScopeInput) return input ? 1 : 0;
    if (scope == kAudioObjectPropertyScopeOutput) return input ? 0 : 1;
    return 0;
}

static OSStatus GetPropertyDataSize(AudioServerPlugInDriverRef d, AudioObjectID obj, pid_t pid, const AudioObjectPropertyAddress* a,
                                    UInt32 qs, const void* qd, UInt32* out) {
    (void)pid; (void)qs; (void)qd;
    if (d != gDriverRef || a == NULL || out == NULL) return kAudioHardwareIllegalOperationError;

    if (obj == kObjectID_PlugIn) {
        switch (a->mSelector) {
            case kAudioObjectPropertyBaseClass:
            case kAudioObjectPropertyClass:              *out = sizeof(AudioClassID); return 0;
            case kAudioObjectPropertyOwner:              *out = sizeof(AudioObjectID); return 0;
            case kAudioObjectPropertyManufacturer:       *out = sizeof(CFStringRef); return 0;
            case kAudioObjectPropertyOwnedObjects:
            case kAudioPlugInPropertyDeviceList:         *out = 2 * sizeof(AudioObjectID); return 0;
            case kAudioPlugInPropertyTranslateUIDToDevice: *out = sizeof(AudioObjectID); return 0;
            case kAudioPlugInPropertyResourceBundle:     *out = sizeof(CFStringRef); return 0;
        }
        return kAudioHardwareUnknownPropertyError;
    }

    if (IsDevice(obj)) {
        switch (a->mSelector) {
            case kAudioObjectPropertyBaseClass:
            case kAudioObjectPropertyClass:              *out = sizeof(AudioClassID); return 0;
            case kAudioObjectPropertyOwner:              *out = sizeof(AudioObjectID); return 0;
            case kAudioObjectPropertyName:
            case kAudioObjectPropertyManufacturer:
            case kAudioDevicePropertyDeviceUID:
            case kAudioDevicePropertyModelUID:           *out = sizeof(CFStringRef); return 0;
            case kAudioObjectPropertyOwnedObjects:
            case kAudioDevicePropertyStreams:            *out = DeviceStreamCount(obj, a->mScope) * sizeof(AudioObjectID); return 0;
            case kAudioObjectPropertyControlList:        *out = 0; return 0;
            case kAudioDevicePropertyTransportType:
            case kAudioDevicePropertyClockDomain:
            case kAudioDevicePropertyDeviceIsAlive:
            case kAudioDevicePropertyDeviceIsRunning:
            case kAudioDevicePropertyDeviceCanBeDefaultDevice:
            case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
            case kAudioDevicePropertyLatency:
            case kAudioDevicePropertySafetyOffset:
            case kAudioDevicePropertyIsHidden:
            case kAudioDevicePropertyZeroTimeStampPeriod:
            case kAudioDevicePropertyClockIsStable:      *out = sizeof(UInt32); return 0;
            case kAudioDevicePropertyRelatedDevices:     *out = sizeof(AudioObjectID); return 0;
            case kAudioDevicePropertyNominalSampleRate:  *out = sizeof(Float64); return 0;
            case kAudioDevicePropertyAvailableNominalSampleRates: *out = kNumSampleRates * sizeof(AudioValueRange); return 0;
            case kAudioDevicePropertyPreferredChannelsForStereo:  *out = 2 * sizeof(UInt32); return 0;
        }
        return kAudioHardwareUnknownPropertyError;
    }

    if (IsStream(obj)) {
        switch (a->mSelector) {
            case kAudioObjectPropertyBaseClass:
            case kAudioObjectPropertyClass:              *out = sizeof(AudioClassID); return 0;
            case kAudioObjectPropertyOwner:              *out = sizeof(AudioObjectID); return 0;
            case kAudioObjectPropertyOwnedObjects:       *out = 0; return 0;
            case kAudioStreamPropertyIsActive:
            case kAudioStreamPropertyDirection:
            case kAudioStreamPropertyTerminalType:
            case kAudioStreamPropertyStartingChannel:
            case kAudioStreamPropertyLatency:            *out = sizeof(UInt32); return 0;
            case kAudioStreamPropertyVirtualFormat:
            case kAudioStreamPropertyPhysicalFormat:     *out = sizeof(AudioStreamBasicDescription); return 0;
            case kAudioStreamPropertyAvailableVirtualFormats:
            case kAudioStreamPropertyAvailablePhysicalFormats: *out = kNumSampleRates * sizeof(AudioStreamRangedDescription); return 0;
        }
        return kAudioHardwareUnknownPropertyError;
    }

    return kAudioHardwareBadObjectError;
}

static OSStatus GetPropertyData(AudioServerPlugInDriverRef d, AudioObjectID obj, pid_t pid, const AudioObjectPropertyAddress* a,
                                UInt32 qs, const void* qd, UInt32 inDataSize, UInt32* outDataSize, void* outData) {
    (void)pid;
    if (d != gDriverRef || a == NULL || outDataSize == NULL || outData == NULL) return kAudioHardwareIllegalOperationError;

    if (obj == kObjectID_PlugIn) {
        switch (a->mSelector) {
            case kAudioObjectPropertyBaseClass: CHECK_SIZE(AudioClassID); *(AudioClassID*)outData = kAudioObjectClassID; return 0;
            case kAudioObjectPropertyClass:     CHECK_SIZE(AudioClassID); *(AudioClassID*)outData = kAudioPlugInClassID; return 0;
            case kAudioObjectPropertyOwner:     CHECK_SIZE(AudioObjectID); *(AudioObjectID*)outData = kAudioObjectUnknown; return 0;
            case kAudioObjectPropertyManufacturer:
                CHECK_SIZE(CFStringRef); *(CFStringRef*)outData = CFSTR(kManufacturer); return 0;
            case kAudioObjectPropertyOwnedObjects:
            case kAudioPlugInPropertyDeviceList: {
                UInt32 n = inDataSize / sizeof(AudioObjectID);
                AudioObjectID* ids = (AudioObjectID*)outData;
                UInt32 w = 0;
                if (w < n) ids[w++] = kObjectID_Device_Mic;
                if (w < n) ids[w++] = kObjectID_Device_Feed;
                *outDataSize = w * sizeof(AudioObjectID);
                return 0;
            }
            case kAudioPlugInPropertyTranslateUIDToDevice: {
                CHECK_SIZE(AudioObjectID);
                if (qs != sizeof(CFStringRef) || qd == NULL) return kAudioHardwareBadPropertySizeError;
                CFStringRef uid = *(const CFStringRef*)qd;
                AudioObjectID result = kAudioObjectUnknown;
                if (uid && CFStringCompare(uid, CFSTR(kMicUID), 0) == kCFCompareEqualTo) result = kObjectID_Device_Mic;
                else if (uid && CFStringCompare(uid, CFSTR(kFeedUID), 0) == kCFCompareEqualTo) result = kObjectID_Device_Feed;
                *(AudioObjectID*)outData = result;
                return 0;
            }
            case kAudioPlugInPropertyResourceBundle:
                CHECK_SIZE(CFStringRef); *(CFStringRef*)outData = CFSTR(""); return 0;
        }
        return kAudioHardwareUnknownPropertyError;
    }

    if (IsDevice(obj)) {
        Boolean mic = (obj == kObjectID_Device_Mic);
        switch (a->mSelector) {
            case kAudioObjectPropertyBaseClass: CHECK_SIZE(AudioClassID); *(AudioClassID*)outData = kAudioObjectClassID; return 0;
            case kAudioObjectPropertyClass:     CHECK_SIZE(AudioClassID); *(AudioClassID*)outData = kAudioDeviceClassID; return 0;
            case kAudioObjectPropertyOwner:     CHECK_SIZE(AudioObjectID); *(AudioObjectID*)outData = kObjectID_PlugIn; return 0;
            case kAudioObjectPropertyName:
                CHECK_SIZE(CFStringRef); *(CFStringRef*)outData = mic ? CFSTR(kMicName) : CFSTR(kFeedName); return 0;
            case kAudioObjectPropertyManufacturer:
                CHECK_SIZE(CFStringRef); *(CFStringRef*)outData = CFSTR(kManufacturer); return 0;
            case kAudioDevicePropertyDeviceUID:
                CHECK_SIZE(CFStringRef); *(CFStringRef*)outData = mic ? CFSTR(kMicUID) : CFSTR(kFeedUID); return 0;
            case kAudioDevicePropertyModelUID:
                CHECK_SIZE(CFStringRef); *(CFStringRef*)outData = CFSTR(kModelUID); return 0;
            case kAudioObjectPropertyOwnedObjects:
            case kAudioDevicePropertyStreams: {
                UInt32 count = DeviceStreamCount(obj, a->mScope);
                UInt32 n = inDataSize / sizeof(AudioObjectID);
                if (count > n) count = n;
                if (count) ((AudioObjectID*)outData)[0] = StreamOf(obj);
                *outDataSize = count * sizeof(AudioObjectID);
                return 0;
            }
            case kAudioObjectPropertyControlList: *outDataSize = 0; return 0;
            case kAudioDevicePropertyTransportType: CHECK_SIZE(UInt32); *(UInt32*)outData = kAudioDeviceTransportTypeVirtual; return 0;
            case kAudioDevicePropertyRelatedDevices: {
                UInt32 n = inDataSize / sizeof(AudioObjectID);
                if (n >= 1) { ((AudioObjectID*)outData)[0] = obj; *outDataSize = sizeof(AudioObjectID); }
                else *outDataSize = 0;
                return 0;
            }
            case kAudioDevicePropertyClockDomain:   CHECK_SIZE(UInt32); *(UInt32*)outData = 0; return 0;
            case kAudioDevicePropertyDeviceIsAlive: CHECK_SIZE(UInt32); *(UInt32*)outData = 1; return 0;
            case kAudioDevicePropertyDeviceIsRunning:
                CHECK_SIZE(UInt32);
                pthread_mutex_lock(&gIOMutex);
                *(UInt32*)outData = (mic ? gIORunningMic : gIORunningFeed) > 0 ? 1 : 0;
                pthread_mutex_unlock(&gIOMutex);
                return 0;
            case kAudioDevicePropertyDeviceCanBeDefaultDevice:
            case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
                CHECK_SIZE(UInt32); *(UInt32*)outData = mic ? 1 : 0; return 0;
            case kAudioDevicePropertyLatency:       CHECK_SIZE(UInt32); *(UInt32*)outData = 0; return 0;
            case kAudioDevicePropertySafetyOffset:  CHECK_SIZE(UInt32); *(UInt32*)outData = 0; return 0;
            case kAudioDevicePropertyIsHidden:      CHECK_SIZE(UInt32); *(UInt32*)outData = mic ? 0 : 1; return 0;
            case kAudioDevicePropertyZeroTimeStampPeriod: CHECK_SIZE(UInt32); *(UInt32*)outData = kRingFrames; return 0;
            case kAudioDevicePropertyClockIsStable: CHECK_SIZE(UInt32); *(UInt32*)outData = 1; return 0;
            case kAudioDevicePropertyNominalSampleRate:
                CHECK_SIZE(Float64);
                pthread_mutex_lock(&gIOMutex);
                *(Float64*)outData = gSampleRate;
                pthread_mutex_unlock(&gIOMutex);
                return 0;
            case kAudioDevicePropertyAvailableNominalSampleRates: {
                UInt32 n = inDataSize / sizeof(AudioValueRange);
                if (n > kNumSampleRates) n = kNumSampleRates;
                AudioValueRange* r = (AudioValueRange*)outData;
                for (UInt32 i = 0; i < n; i++) { r[i].mMinimum = kSampleRates[i]; r[i].mMaximum = kSampleRates[i]; }
                *outDataSize = n * sizeof(AudioValueRange);
                return 0;
            }
            case kAudioDevicePropertyPreferredChannelsForStereo:
                if (inDataSize < 2 * sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
                ((UInt32*)outData)[0] = 1; ((UInt32*)outData)[1] = 2;
                *outDataSize = 2 * sizeof(UInt32);
                return 0;
        }
        return kAudioHardwareUnknownPropertyError;
    }

    if (IsStream(obj)) {
        Boolean mic = IsMicSide(obj);
        switch (a->mSelector) {
            case kAudioObjectPropertyBaseClass: CHECK_SIZE(AudioClassID); *(AudioClassID*)outData = kAudioObjectClassID; return 0;
            case kAudioObjectPropertyClass:     CHECK_SIZE(AudioClassID); *(AudioClassID*)outData = kAudioStreamClassID; return 0;
            case kAudioObjectPropertyOwner:     CHECK_SIZE(AudioObjectID); *(AudioObjectID*)outData = DeviceOf(obj); return 0;
            case kAudioObjectPropertyOwnedObjects: *outDataSize = 0; return 0;
            case kAudioStreamPropertyIsActive:  CHECK_SIZE(UInt32); *(UInt32*)outData = 1; return 0;
            case kAudioStreamPropertyDirection: CHECK_SIZE(UInt32); *(UInt32*)outData = mic ? 1 : 0; return 0;
            case kAudioStreamPropertyTerminalType:
                CHECK_SIZE(UInt32); *(UInt32*)outData = mic ? kAudioStreamTerminalTypeMicrophone : kAudioStreamTerminalTypeLine; return 0;
            case kAudioStreamPropertyStartingChannel: CHECK_SIZE(UInt32); *(UInt32*)outData = 1; return 0;
            case kAudioStreamPropertyLatency:   CHECK_SIZE(UInt32); *(UInt32*)outData = 0; return 0;
            case kAudioStreamPropertyVirtualFormat:
            case kAudioStreamPropertyPhysicalFormat: {
                CHECK_SIZE(AudioStreamBasicDescription);
                pthread_mutex_lock(&gIOMutex);
                FillASBD((AudioStreamBasicDescription*)outData, gSampleRate);
                pthread_mutex_unlock(&gIOMutex);
                return 0;
            }
            case kAudioStreamPropertyAvailableVirtualFormats:
            case kAudioStreamPropertyAvailablePhysicalFormats: {
                UInt32 n = inDataSize / sizeof(AudioStreamRangedDescription);
                if (n > kNumSampleRates) n = kNumSampleRates;
                AudioStreamRangedDescription* r = (AudioStreamRangedDescription*)outData;
                for (UInt32 i = 0; i < n; i++) {
                    FillASBD(&r[i].mFormat, kSampleRates[i]);
                    r[i].mSampleRateRange.mMinimum = kSampleRates[i];
                    r[i].mSampleRateRange.mMaximum = kSampleRates[i];
                }
                *outDataSize = n * sizeof(AudioStreamRangedDescription);
                return 0;
            }
        }
        return kAudioHardwareUnknownPropertyError;
    }

    return kAudioHardwareBadObjectError;
}

static OSStatus RequestRate(Float64 rate) {
    if (!IsSupportedRate(rate)) return kAudioDeviceUnsupportedFormatError;
    pthread_mutex_lock(&gIOMutex);
    Float64 current = gSampleRate;
    pthread_mutex_unlock(&gIOMutex);
    if (rate == current) return 0;
    // Both devices share the clock, so both get the change.
    gHost->RequestDeviceConfigurationChange(gHost, kObjectID_Device_Mic, (UInt64)rate, NULL);
    gHost->RequestDeviceConfigurationChange(gHost, kObjectID_Device_Feed, (UInt64)rate, NULL);
    return 0;
}

static OSStatus SetPropertyData(AudioServerPlugInDriverRef d, AudioObjectID obj, pid_t pid, const AudioObjectPropertyAddress* a,
                                UInt32 qs, const void* qd, UInt32 inDataSize, const void* inData) {
    (void)pid; (void)qs; (void)qd;
    if (d != gDriverRef || a == NULL || inData == NULL) return kAudioHardwareIllegalOperationError;
    if (IsDevice(obj) && a->mSelector == kAudioDevicePropertyNominalSampleRate) {
        if (inDataSize != sizeof(Float64)) return kAudioHardwareBadPropertySizeError;
        return RequestRate(*(const Float64*)inData);
    }
    if (IsStream(obj) && (a->mSelector == kAudioStreamPropertyVirtualFormat || a->mSelector == kAudioStreamPropertyPhysicalFormat)) {
        if (inDataSize != sizeof(AudioStreamBasicDescription)) return kAudioHardwareBadPropertySizeError;
        const AudioStreamBasicDescription* f = (const AudioStreamBasicDescription*)inData;
        if (f->mFormatID != kAudioFormatLinearPCM || f->mChannelsPerFrame != kChannels || f->mBitsPerChannel != 32)
            return kAudioDeviceUnsupportedFormatError;
        return RequestRate(f->mSampleRate);
    }
    return kAudioHardwareUnknownPropertyError;
}

#pragma mark - IO

static OSStatus StartIO(AudioServerPlugInDriverRef d, AudioObjectID dev, UInt32 client) {
    (void)client;
    if (d != gDriverRef || !IsDevice(dev)) return kAudioHardwareBadObjectError;
    Boolean notify = false;
    pthread_mutex_lock(&gIOMutex);
    UInt64* counter = (dev == kObjectID_Device_Mic) ? &gIORunningMic : &gIORunningFeed;
    if (gIORunningMic == 0 && gIORunningFeed == 0) {
        gNumberTimeStamps = 0;
        gAnchorHostTime = mach_absolute_time();
        memset(gRing, 0, kRingFrames * kBytesPerFrame);
        atomic_store(&gLastWriteEnd, 0);
    }
    if (*counter == 0) notify = true;
    (*counter)++;
    pthread_mutex_unlock(&gIOMutex);
    if (notify) {
        AudioObjectPropertyAddress addr = { kAudioDevicePropertyDeviceIsRunning, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
        gHost->PropertiesChanged(gHost, dev, 1, &addr);
    }
    return 0;
}

static OSStatus StopIO(AudioServerPlugInDriverRef d, AudioObjectID dev, UInt32 client) {
    (void)client;
    if (d != gDriverRef || !IsDevice(dev)) return kAudioHardwareBadObjectError;
    Boolean notify = false;
    pthread_mutex_lock(&gIOMutex);
    UInt64* counter = (dev == kObjectID_Device_Mic) ? &gIORunningMic : &gIORunningFeed;
    if (*counter > 0) { (*counter)--; if (*counter == 0) notify = true; }
    pthread_mutex_unlock(&gIOMutex);
    if (notify) {
        AudioObjectPropertyAddress addr = { kAudioDevicePropertyDeviceIsRunning, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
        gHost->PropertiesChanged(gHost, dev, 1, &addr);
    }
    return 0;
}

static OSStatus GetZeroTimeStamp(AudioServerPlugInDriverRef d, AudioObjectID dev, UInt32 client, Float64* outSampleTime, UInt64* outHostTime, UInt64* outSeed) {
    (void)client;
    if (d != gDriverRef || !IsDevice(dev)) return kAudioHardwareBadObjectError;
    pthread_mutex_lock(&gIOMutex);
    UInt64 now = mach_absolute_time();
    Float64 ticksPerPeriod = gHostTicksPerFrame * (Float64)kRingFrames;
    UInt64 nextHostTime = gAnchorHostTime + (UInt64)((Float64)(gNumberTimeStamps + 1) * ticksPerPeriod);
    if (nextHostTime <= now) gNumberTimeStamps++;
    *outSampleTime = (Float64)(gNumberTimeStamps * kRingFrames);
    *outHostTime = gAnchorHostTime + (UInt64)((Float64)gNumberTimeStamps * ticksPerPeriod);
    *outSeed = 1;
    pthread_mutex_unlock(&gIOMutex);
    return 0;
}

static OSStatus WillDoIOOperation(AudioServerPlugInDriverRef d, AudioObjectID dev, UInt32 client, UInt32 op, Boolean* outWillDo, Boolean* outInPlace) {
    (void)client;
    if (d != gDriverRef || !IsDevice(dev)) return kAudioHardwareBadObjectError;
    Boolean will = false;
    if (dev == kObjectID_Device_Mic && op == kAudioServerPlugInIOOperationReadInput) will = true;
    if (dev == kObjectID_Device_Feed && op == kAudioServerPlugInIOOperationWriteMix) will = true;
    if (outWillDo) *outWillDo = will;
    if (outInPlace) *outInPlace = true;
    return 0;
}

static OSStatus BeginIOOperation(AudioServerPlugInDriverRef d, AudioObjectID dev, UInt32 c, UInt32 op, UInt32 n, const AudioServerPlugInIOCycleInfo* info) {
    (void)c; (void)op; (void)n; (void)info;
    return (d == gDriverRef && IsDevice(dev)) ? 0 : kAudioHardwareBadObjectError;
}

static OSStatus EndIOOperation(AudioServerPlugInDriverRef d, AudioObjectID dev, UInt32 c, UInt32 op, UInt32 n, const AudioServerPlugInIOCycleInfo* info) {
    (void)c; (void)op; (void)n; (void)info;
    return (d == gDriverRef && IsDevice(dev)) ? 0 : kAudioHardwareBadObjectError;
}

static OSStatus DoIOOperation(AudioServerPlugInDriverRef d, AudioObjectID dev, AudioObjectID stream, UInt32 client, UInt32 op,
                              UInt32 frames, const AudioServerPlugInIOCycleInfo* info, void* ioMain, void* ioSecondary) {
    (void)client; (void)stream; (void)ioSecondary;
    if (d != gDriverRef || !IsDevice(dev)) return kAudioHardwareBadObjectError;
    if (ioMain == NULL || gRing == NULL || frames == 0) return 0;
    if (frames > kRingFrames) frames = kRingFrames;

    Float32* buf = (Float32*)ioMain;

    if (dev == kObjectID_Device_Feed && op == kAudioServerPlugInIOOperationWriteMix) {
        UInt64 t = (UInt64)info->mOutputTime.mSampleTime;
        UInt32 start = (UInt32)(t % kRingFrames);
        UInt32 first = kRingFrames - start; if (first > frames) first = frames;
        memcpy(gRing + start * kChannels, buf, first * kBytesPerFrame);
        if (frames > first) memcpy(gRing, buf + first * kChannels, (frames - first) * kBytesPerFrame);
        atomic_store(&gLastWriteEnd, t + frames);
        return 0;
    }

    if (dev == kObjectID_Device_Mic && op == kAudioServerPlugInIOOperationReadInput) {
        UInt64 t = (UInt64)info->mInputTime.mSampleTime;
        UInt64 lastEnd = atomic_load(&gLastWriteEnd);
        // Nothing written recently (app not feeding, or feed stopped): silence instead of stale audio.
        Boolean silent = (gIORunningFeed == 0 || lastEnd == 0 || t + frames + kRingFrames / 2 < lastEnd || t > lastEnd + kRingFrames / 2);
        if (silent) {
            memset(buf, 0, frames * kBytesPerFrame);
            return 0;
        }
        UInt32 start = (UInt32)(t % kRingFrames);
        UInt32 first = kRingFrames - start; if (first > frames) first = frames;
        memcpy(buf, gRing + start * kChannels, first * kBytesPerFrame);
        if (frames > first) memcpy(buf + first * kChannels, gRing, (frames - first) * kBytesPerFrame);
        return 0;
    }
    return 0;
}
