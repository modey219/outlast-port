#pragma once

#include <cstddef>
#include <cstdint>

namespace outlast {
namespace platform {

// Minimal audio interface stub. Phase 2 will wire to AVAudioEngine / OpenAL.
class AudioSystem {
public:
    static AudioSystem& Instance();

    bool Initialize();
    void Shutdown();
    bool IsInitialized() const;

    // Plays a raw PCM buffer (S16LE stereo). Stub: logs and returns false on iOS until implemented.
    bool PlayPCM(const int16_t* samples, size_t frameCount, int sampleRate, int channels);

    void SetMasterVolume(float volume); // 0..1
    float GetMasterVolume() const;

private:
    AudioSystem() = default;
    bool m_initialized = false;
    float m_masterVolume = 1.0f;
};

} // namespace platform
} // namespace outlast
