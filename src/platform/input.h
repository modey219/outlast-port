#pragma once

#include <cstdint>

namespace outlast {
namespace platform {

// Minimal input abstraction. Phase 2 will wire to GCController / UIKit touch.
enum class Button : uint32_t {
    Up = 0,
    Down,
    Left,
    Right,
    A,
    B,
    X,
    Y,
    L1,
    R1,
    L2,
    R2,
    Start,
    Select,
    L3,
    R3,
    Count
};

struct InputState {
    bool buttons[static_cast<uint32_t>(Button::Count)] = {};
    float leftStickX = 0.0f;
    float leftStickY = 0.0f;
    float rightStickX = 0.0f;
    float rightStickY = 0.0f;
    float leftTrigger = 0.0f;
    float rightTrigger = 0.0f;
};

class InputSystem {
public:
    static InputSystem& Instance();

    bool Initialize();
    void Shutdown();
    void Poll(); // reads controllers/touch state into m_state

    const InputState& GetState() const;
    bool IsButtonDown(Button b) const;

private:
    InputSystem() = default;
    bool m_initialized = false;
    InputState m_state{};
};

} // namespace platform
} // namespace outlast
