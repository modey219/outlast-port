#include "platform/input.h"
#include "core/logger.h"

#if defined(__APPLE__)
#import <Foundation/Foundation.h>
#import <GameController/GameController.h>
#endif

namespace outlast {
namespace platform {

InputSystem& InputSystem::Instance() {
    static InputSystem s;
    return s;
}

bool InputSystem::Initialize() {
    if (m_initialized) return true;
    OL_LOGI("input", "Initializing input system...");
#if defined(__APPLE__)
    @autoreleasepool {
        // Enable discovery of wireless controllers.
        [GCController startWirelessControllerDiscoveryWithCompletionHandler:^{
            OL_LOGI("input", "GCController wireless discovery completed.");
        }];
        NSArray<GCController*>* controllers = [GCController controllers];
        OL_LOGI("input", "Connected controllers at init: %lu", (unsigned long)controllers.count);
    }
#endif
    m_initialized = true;
    OL_LOGI("input", "Input system initialized (GCController polling stub).");
    return true;
}

void InputSystem::Shutdown() {
    if (!m_initialized) return;
#if defined(__APPLE__)
    @autoreleasepool {
        [GCController stopWirelessControllerDiscovery];
    }
#endif
    OL_LOGI("input", "Input system shut down.");
    m_initialized = false;
}

void InputSystem::Poll() {
    if (!m_initialized) return;
    // Reset transient state.
    m_state = InputState{};

#if defined(__APPLE__)
    @autoreleasepool {
        NSArray<GCController*>* controllers = [GCController controllers];
        if (controllers.count == 0) return;
        GCController* c = controllers.firstObject;
        if (!c) return;

        GCExtendedGamepad* pad = c.extendedGamepad;
        if (pad) {
            m_state.buttons[static_cast<uint32_t>(Button::Up)]    = pad.dpad.up.pressed;
            m_state.buttons[static_cast<uint32_t>(Button::Down)]  = pad.dpad.down.pressed;
            m_state.buttons[static_cast<uint32_t>(Button::Left)]  = pad.dpad.left.pressed;
            m_state.buttons[static_cast<uint32_t>(Button::Right)] = pad.dpad.right.pressed;
            m_state.buttons[static_cast<uint32_t>(Button::A)]     = pad.buttonA.pressed;
            m_state.buttons[static_cast<uint32_t>(Button::B)]     = pad.buttonB.pressed;
            m_state.buttons[static_cast<uint32_t>(Button::X)]     = pad.buttonX.pressed;
            m_state.buttons[static_cast<uint32_t>(Button::Y)]     = pad.buttonY.pressed;
            m_state.buttons[static_cast<uint32_t>(Button::L1)]    = pad.leftShoulder.pressed;
            m_state.buttons[static_cast<uint32_t>(Button::R1)]    = pad.rightShoulder.pressed;
            m_state.buttons[static_cast<uint32_t>(Button::L2)]    = pad.leftTrigger.pressed;
            m_state.buttons[static_cast<uint32_t>(Button::R2)]    = pad.rightTrigger.pressed;
            m_state.buttons[static_cast<uint32_t>(Button::L3)]    = pad.leftThumbstickButton ? pad.leftThumbstickButton.pressed : NO;
            m_state.buttons[static_cast<uint32_t>(Button::R3)]    = pad.rightThumbstickButton ? pad.rightThumbstickButton.pressed : NO;
            m_state.buttons[static_cast<uint32_t>(Button::Start)] = pad.buttonMenu.pressed;
            m_state.buttons[static_cast<uint32_t>(Button::Select)]= pad.buttonOptions ? pad.buttonOptions.pressed : NO;
            m_state.leftStickX = pad.leftThumbstick.xAxis.value;
            m_state.leftStickY = pad.leftThumbstick.yAxis.value;
            m_state.rightStickX = pad.rightThumbstick.xAxis.value;
            m_state.rightStickY = pad.rightThumbstick.yAxis.value;
            m_state.leftTrigger = pad.leftTrigger.value;
            m_state.rightTrigger = pad.rightTrigger.value;
        }
    }
#endif
}

const InputState& InputSystem::GetState() const { return m_state; }

bool InputSystem::IsButtonDown(Button b) const {
    uint32_t i = static_cast<uint32_t>(b);
    if (i >= static_cast<uint32_t>(Button::Count)) return false;
    return m_state.buttons[i];
}

} // namespace platform
} // namespace outlast
