#include "platform/input.h"

namespace outlast {
namespace platform {

InputSystem& InputSystem::Instance() { static InputSystem s; return s; }
bool InputSystem::Initialize() { m_initialized = true; return true; }
void InputSystem::Shutdown() { m_initialized = false; }
void InputSystem::Poll() {}
const InputState& InputSystem::GetState() const { return m_state; }
bool InputSystem::IsButtonDown(Button b) const {
    uint32_t i = static_cast<uint32_t>(b);
    if (i >= static_cast<uint32_t>(Button::Count)) return false;
    return m_state.buttons[i];
}

} // namespace platform
} // namespace outlast
