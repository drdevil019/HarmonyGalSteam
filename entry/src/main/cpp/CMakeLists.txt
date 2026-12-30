cmake_minimum_required(VERSION 3.16)
project(galengine LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_C_STANDARD 11)

add_library(galengine SHARED
    napi_init.cpp
    steam_crypto.cpp
    archive_formats.cpp
    web_package.cpp
    vn_renderer.cpp
    crash_guard.cpp
    thirdparty/zstddeclib.c
)

target_include_directories(galengine PRIVATE ${CMAKE_CURRENT_SOURCE_DIR} ${CMAKE_CURRENT_SOURCE_DIR}/thirdparty)

# Standard HarmonyOS NEXT NDK libraries (guaranteed available on HarmonyOS 5 / 6 / 7)
target_link_libraries(galengine PUBLIC
    libace_napi.z.so
    libace_ndk.z.so
    libhilog_ndk.z.so
    libEGL.so
    libGLESv3.so
    libohaudio.so
    z
    dl
)
