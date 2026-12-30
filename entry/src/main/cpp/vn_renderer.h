#pragma once

#include <ace/xcomponent/native_interface_xcomponent.h>
#include <EGL/egl.h>
#include <GLES3/gl3.h>
#include <atomic>
#include <mutex>
#include <string>

namespace harmonygal {

struct VnVisualState {
    std::string bgKey = "bg_sakura_evening";
    std::string leftSprite;
    std::string centerSprite;
    std::string rightSprite;
    float touchRippleX = 0.5f;
    float touchRippleY = 0.5f;
    float touchRippleAge = 1.0f;
    float transitionAlpha = 1.0f;
};

class VnRenderer {
public:
    static VnRenderer& Instance();

    void AttachSurface(OH_NativeXComponent* component, void* window, uint64_t width, uint64_t height);
    void ResizeSurface(uint64_t width, uint64_t height);
    void DetachSurface();
    void SetVisualState(const std::string& bg, const std::string& left, const std::string& center, const std::string& right);
    void OnTouch(float normX, float normY, int action);
    void RenderFrame();

    bool PlayAudioChannel(const std::string& channel, const std::string& filePath, bool loop, float volume);
    void StopAudioChannel(const std::string& channel);
    bool LoadExternalSoPlugin(const std::string& soPath, const std::string& gameDir);

private:
    VnRenderer() = default;
    bool InitEgl(void* window);
    void InitShaders();
    void ReleaseEgl();

    std::mutex mutex_;
    EGLDisplay eglDisplay_ = EGL_NO_DISPLAY;
    EGLConfig eglConfig_ = nullptr;
    EGLSurface eglSurface_ = EGL_NO_SURFACE;
    EGLContext eglContext_ = EGL_NO_CONTEXT;
    GLuint program_ = 0;
    uint64_t width_ = 1280;
    uint64_t height_ = 720;
    VnVisualState state_;
    void* externalPluginHandle_ = nullptr;
    std::atomic<uint64_t> frameCounter_{0};
};

} // namespace harmonygal
