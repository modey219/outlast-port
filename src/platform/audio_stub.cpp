#include "platform/audio.h"
#include "core/logger.h"

namespace outlast {
namespace platform {

AudioSystem& AudioSystem::Instance() { static AudioSystem s; return s; }
bool AudioSystem::Initialize() {
    if (m_initialized) return true;
    m_initialized = true;
    OL_LOGI("audio", "Audio stub initialized (desktop build).");
    return true;
}
void AudioSystem::Shutdown() { m_initialized = false; }
bool AudioSystem::IsInitialized() const { return m_initialized; }
bool AudioSystem::PlayPCM(const int16_t*, size_t, int, int) { return false; }
void AudioSystem::SetMasterVolume(float v) { if (v < 0) v = 0; if (v > 1) v = 1; m_masterVolume = v; }
float AudioSystem::GetMasterVolume() const { return m_masterVolume; }

} // namespace platform
} // namespace outlast
