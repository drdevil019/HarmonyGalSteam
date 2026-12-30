cmake_minimum_required(VERSION 3.16)
project(galengine LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

add_library(galengine SHARED
    napi_init.cpp
    steam_crypto.cpp
    archive_formats.cpp
    vn_renderer.cpp
)

target_include_directories(galengine PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})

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
