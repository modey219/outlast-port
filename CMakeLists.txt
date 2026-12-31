cmake_minimum_required(VERSION 3.21)
project(OutlastPort LANGUAGES C CXX OBJCXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
set(CMAKE_OBJCXX_STANDARD 17)
set(CMAKE_OBJCXX_STANDARD_REQUIRED ON)

option(OUTLAST_BUILD_IOS_APP "Build the iOS .app bundle" ON)
option(OUTLAST_BUILD_INSPECTOR "Build the desktop/CI inspector CLI" ON)
option(OUTLAST_MINIMAL_LAUNCH "Build minimal diagnostic launch (no UI/Metal)" OFF)

# Shared core/loader/platform-agnostic sources
set(OUTLAST_CORE_SOURCES
    src/core/logger.cpp
    src/graphics/metal_shim/performance.cpp
)

set(OUTLAST_LOADER_SOURCES
    src/loader/binary_inspector.cpp
    src/loader/inspector_main.cpp
)

set(OUTLAST_PLATFORM_COMMON_HEADERS
    src/core/logger.h
    src/loader/binary_inspector.h
    src/platform/ios_paths.h
    src/platform/audio.h
    src/platform/input.h
)

set(OUTLAST_GRAPHICS_HEADERS
    src/graphics/metal_shim/metal_shim.h
)

# Platform-specific implementations selected by target platform
if(APPLE)
    set(OUTLAST_PLATFORM_SOURCES
        src/platform/ios_paths.mm
        src/platform/audio.mm
        src/platform/input.mm
    )
    set(OUTLAST_GRAPHICS_SOURCES
        src/graphics/metal_shim/metal_shim.mm
        src/graphics/metal_shim/metal_benchmark.mm
    )
else()
    # Minimal stubs for non-Apple desktop builds (inspector-only).
    set(OUTLAST_PLATFORM_SOURCES
        src/platform/ios_paths_desktop.cpp
        src/platform/audio_stub.cpp
        src/platform/input_stub.cpp
    )
    set(OUTLAST_GRAPHICS_SOURCES
        src/graphics/metal_shim/metal_shim_stub.cpp
    )
endif()

# Desktop/CI inspector CLI (runs on macOS/linux/windows runners; on iOS we also can build but not needed)
if(OUTLAST_BUILD_INSPECTOR)
    add_executable(outlast_inspector
        ${OUTLAST_CORE_SOURCES}
        ${OUTLAST_LOADER_SOURCES}
        ${OUTLAST_PLATFORM_SOURCES}
    )
    target_include_directories(outlast_inspector PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/src)
    target_compile_definitions(outlast_inspector PRIVATE OUTLAST_INSPECTOR_CLI=1)
    if(APPLE AND NOT IOS)
        target_link_libraries(outlast_inspector PRIVATE "-framework Foundation")
    endif()
    if(WIN32)
        target_compile_definitions(outlast_inspector PRIVATE _CRT_SECURE_NO_WARNINGS NOMINMAX)
    endif()
endif()

# iOS App bundle
if(OUTLAST_BUILD_IOS_APP AND IOS)
    set(OUTLAST_IOS_SOURCES
        src/app/ios_app.mm
        ${OUTLAST_CORE_SOURCES}
        ${OUTLAST_LOADER_SOURCES}
        ${OUTLAST_PLATFORM_SOURCES}
        ${OUTLAST_GRAPHICS_SOURCES}
    )

    add_executable(OutlastPort MACOSX_BUNDLE ${OUTLAST_IOS_SOURCES})
    target_include_directories(OutlastPort PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/src)
    target_compile_definitions(OutlastPort PRIVATE OUTLAST_IOS_APP=1)
    if(OUTLAST_MINIMAL_LAUNCH)
        target_compile_definitions(OutlastPort PRIVATE OUTLAST_MINIMAL_LAUNCH=1)
    endif()

    set_target_properties(OutlastPort PROPERTIES
        MACOSX_BUNDLE TRUE
        MACOSX_BUNDLE_GUI_IDENTIFIER "com.outlastport.wrapper"
        MACOSX_BUNDLE_BUNDLE_NAME "OutlastPort"
        MACOSX_BUNDLE_BUNDLE_VERSION "0.2.0"
        MACOSX_BUNDLE_SHORT_VERSION_STRING "0.2.0"
        MACOSX_BUNDLE_INFO_PLIST "${CMAKE_CURRENT_SOURCE_DIR}/ios/Info.plist"
        XCODE_ATTRIBUTE_PRODUCT_BUNDLE_IDENTIFIER "com.outlastport.wrapper"
        XCODE_ATTRIBUTE_IPHONEOS_DEPLOYMENT_TARGET "15.0"
        XCODE_ATTRIBUTE_TARGETED_DEVICE_FAMILY "1,2" # iPhone + iPad
        XCODE_ATTRIBUTE_ARCHS "arm64"
        XCODE_ATTRIBUTE_VALID_ARCHS "arm64"
        XCODE_ATTRIBUTE_ONLY_ACTIVE_ARCH "NO"
        XCODE_ATTRIBUTE_CODE_SIGNING_ALLOWED "NO"
        XCODE_ATTRIBUTE_CODE_SIGNING_REQUIRED "NO"
        XCODE_ATTRIBUTE_CODE_SIGN_IDENTITY ""
        XCODE_ATTRIBUTE_DEVELOPMENT_TEAM ""
        XCODE_ATTRIBUTE_CLANG_ENABLE_OBJC_ARC "YES"
        XCODE_ATTRIBUTE_ENABLE_BITCODE "NO"
        XCODE_ATTRIBUTE_SUPPORTED_PLATFORMS "iphoneos"
        XCODE_ATTRIBUTE_SDKROOT "iphoneos"
        XCODE_ATTRIBUTE_ASSETCATALOG_COMPILER_APPICON_NAME "AppIcon"
    )

    target_link_libraries(OutlastPort PRIVATE
        "-framework Foundation"
        "-framework UIKit"
        "-framework CoreGraphics"
        "-framework Metal"
        "-framework QuartzCore"
        "-framework GameController"
        "-framework AVFoundation"
    )

    # Resources
    set_source_files_properties(ios/LaunchScreen.storyboard PROPERTIES MACOSX_PACKAGE_LOCATION Resources)
    set_source_files_properties(ios/Assets.xcassets PROPERTIES MACOSX_PACKAGE_LOCATION Resources)
    target_sources(OutlastPort PRIVATE
        ios/LaunchScreen.storyboard
        ios/Assets.xcassets
    )
endif()

message(STATUS "OutlastPort: IOS=${IOS} APP=${OUTLAST_BUILD_IOS_APP} INSPECTOR=${OUTLAST_BUILD_INSPECTOR}")
