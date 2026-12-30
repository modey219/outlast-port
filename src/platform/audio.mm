#include "platform/audio.h"
#include "core/logger.h"

#if defined(__APPLE__)
#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>
#endif

namespace outlast {
namespace platform {

AudioSystem& AudioSystem::Instance() {
    static AudioSystem s;
    return s;
}

bool AudioSystem::Initialize() {
    if (m_initialized) return true;
    OL_LOGI("audio", "Initializing audio system (phase 1 stub)...");
#if defined(__APPLE__) && defined(TARGET_OS_IPHONE) && TARGET_OS_IPHONE
    @autoreleasepool {
        NSError* err = nil;
        AVAudioSession* session = [AVAudioSession sharedInstance];
        BOOL ok = [session setCategory:AVAudioSessionCategoryAmbient error:&err];
        if (!ok || err) {
            OL_LOGW("audio", "AVAudioSession setCategory failed: %s", err ? [[err localizedDescription] UTF8String] : "unknown");
        }
        err = nil;
        ok = [session setActive:YES error:&err];
        if (!ok || err) {
            OL_LOGW("audio", "AVAudioSession setActive failed: %s", err ? [[err localizedDescription] UTF8String] : "unknown");
        } else {
            OL_LOGI("audio", "AVAudioSession activated (Ambient).");
        }
    }
#endif
    m_initialized = true;
    OL_LOGI("audio", "Audio system initialized (stub). PCM playback not yet wired.");
    return true;
}

void AudioSystem::Shutdown() {
    if (!m_initialized) return;
    OL_LOGI("audio", "Shutting down audio system.");
    m_initialized = false;
}

bool AudioSystem::IsInitialized() const { return m_initialized; }

bool AudioSystem::PlayPCM(const int16_t* samples, size_t frameCount, int sampleRate, int channels) {
    (void)samples; (void)frameCount; (void)sampleRate; (void)channels;
    OL_LOGW("audio", "PlayPCM called but not implemented (frames=%zu rate=%d ch=%d)", frameCount, sampleRate, channels);
    return false;
}

void AudioSystem::SetMasterVolume(float volume) {
    if (volume < 0.0f) volume = 0.0f;
    if (volume > 1.0f) volume = 1.0f;
    m_masterVolume = volume;
    OL_LOGI("audio", "Master volume set to %.2f", m_masterVolume);
}

float AudioSystem::GetMasterVolume() const { return m_masterVolume; }

} // namespace platform
} // namespace outlast
