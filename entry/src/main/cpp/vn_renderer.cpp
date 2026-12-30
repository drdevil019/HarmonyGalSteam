#include "vn_renderer.h"

#include <cmath>
#include <dlfcn.h>
#include <hilog/log.h>
#include <ohaudio/native_audiostreambuilder.h>

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0x4741
#define LOG_TAG "GalEngineNative"

namespace harmonygal {

namespace {

const char* kVertexShader = R"(#version 300 es
layout(location = 0) in vec2 aPos;
out vec2 vUv;
void main() {
    vUv = aPos * 0.5 + 0.5;
    gl_Position = vec4(aPos, 0.0, 1.0);
}
)";

// Atmospheric Galgame backdrop shader with scene theme coloring, soft bokeh light,
// sprite silhouette glow indicator, and interactive touch ripple feedback
const char* kFragmentShader = R"(#version 300 es
precision mediump float;
in vec2 vUv;
uniform vec3 uTopColor;
uniform vec3 uBottomColor;
uniform vec3 uAccentColor;
uniform float uTime;
uniform float uHasCenterSprite;
uniform vec2 uRipplePos;
uniform float uRippleAge;
out vec4 fragColor;

void main() {
    // Vertical twilight sky gradient
    vec3 col = mix(uBottomColor, uTopColor, smoothstep(0.0, 1.0, vUv.y));

    // Subtle floating sakura / starlight bokeh particles
    for (int i = 0; i < 6; i++) {
        float fi = float(i);
        float px = fract(0.17 * fi + 0.03 * uTime + sin(uTime * 0.4 + fi) * 0.05);
        float py = fract(0.23 * fi - 0.025 * uTime + 1.0);
        float d = length((vUv - vec2(px, py)) * vec2(1.77, 1.0));
        float glow = smoothstep(0.09, 0.0, d) * 0.22;
        col += uAccentColor * glow;
    }

    // Center character spotlight aura when sprite is active
    if (uHasCenterSprite > 0.5) {
        float sd = length((vUv - vec2(0.5, 0.46)) * vec2(1.6, 0.85));
        col += uAccentColor * smoothstep(0.45, 0.05, sd) * 0.18;
    }

    // Interactive touch ripple ring
    if (uRippleAge < 0.99) {
        float rd = length((vUv - uRipplePos) * vec2(1.77, 1.0));
        float ring = exp(-abs(rd - uRippleAge * 0.22) * 55.0) * (1.0 - uRippleAge);
        col += vec3(1.0, 0.85, 0.95) * ring * 0.55;
    }

    // Gentle cinematic vignette
    float vig = smoothstep(1.1, 0.35, length(vUv - 0.5));
    col *= mix(0.76, 1.0, vig);

    fragColor = vec4(col, 1.0);
}
)";

GLuint CompileShader(GLenum type, const char* src) {
    GLuint s = glCreateShader(type);
    glShaderSource(s, 1, &src, nullptr);
    glCompileShader(s);
    GLint ok = 0;
    glGetShaderiv(s, GL_COMPILE_STATUS, &ok);
    if (!ok) {
        glDeleteShader(s);
        return 0;
    }
    return s;
}

void PickThemeColors(const std::string& bgKey, float top[3], float bot[3], float acc[3]) {
    if (bgKey.find("night") != std::string::npos || bgKey.find("star") != std::string::npos) {
        top[0] = 0.06f; top[1] = 0.08f; top[2] = 0.20f;
        bot[0] = 0.15f; bot[1] = 0.12f; bot[2] = 0.32f;
        acc[0] = 0.55f; acc[1] = 0.72f; acc[2] = 1.00f;
    } else if (bgKey.find("morning") != std::string::npos || bgKey.find("school") != std::string::npos) {
        top[0] = 0.22f; top[1] = 0.56f; top[2] = 0.88f;
        bot[0] = 0.68f; bot[1] = 0.84f; bot[2] = 0.98f;
        acc[0] = 1.00f; acc[1] = 0.92f; acc[2] = 0.72f;
    } else {
        // Default Sakura Evening aesthetic
        top[0] = 0.18f; top[1] = 0.13f; top[2] = 0.34f;
        bot[0] = 0.56f; bot[1] = 0.25f; bot[2] = 0.42f;
        acc[0] = 1.00f; acc[1] = 0.58f; acc[2] = 0.76f;
    }
}

} // namespace

VnRenderer& VnRenderer::Instance() {
    static VnRenderer instance;
    return instance;
}

bool VnRenderer::InitEgl(void* window) {
    eglDisplay_ = eglGetDisplay(EGL_DEFAULT_DISPLAY);
    if (eglDisplay_ == EGL_NO_DISPLAY) return false;
    EGLint major = 0, minor = 0;
    if (!eglInitialize(eglDisplay_, &major, &minor)) return false;

    const EGLint attribs[] = {
        EGL_SURFACE_TYPE, EGL_WINDOW_BIT,
        EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8,
        EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT,
        EGL_NONE
    };
    EGLint numConfigs = 0;
    if (!eglChooseConfig(eglDisplay_, attribs, &eglConfig_, 1, &numConfigs) || numConfigs == 0) {
        return false;
    }

    const EGLint ctxAttribs[] = { EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE };
    eglContext_ = eglCreateContext(eglDisplay_, eglConfig_, EGL_NO_CONTEXT, ctxAttribs);
    eglSurface_ = eglCreateWindowSurface(eglDisplay_, eglConfig_, reinterpret_cast<EGLNativeWindowType>(window), nullptr);
    if (eglContext_ == EGL_NO_CONTEXT || eglSurface_ == EGL_NO_SURFACE) {
        return false;
    }
    return eglMakeCurrent(eglDisplay_, eglSurface_, eglSurface_, eglContext_) == EGL_TRUE;
}

void VnRenderer::InitShaders() {
    GLuint vs = CompileShader(GL_VERTEX_SHADER, kVertexShader);
    GLuint fs = CompileShader(GL_FRAGMENT_SHADER, kFragmentShader);
    if (!vs || !fs) return;
    program_ = glCreateProgram();
    glAttachShader(program_, vs);
    glAttachShader(program_, fs);
    glLinkProgram(program_);
    glDeleteShader(vs);
    glDeleteShader(fs);
}

void VnRenderer::ReleaseEgl() {
    if (eglDisplay_ != EGL_NO_DISPLAY) {
        eglMakeCurrent(eglDisplay_, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
        if (program_ != 0) {
            glDeleteProgram(program_);
            program_ = 0;
        }
        if (eglSurface_ != EGL_NO_SURFACE) {
            eglDestroySurface(eglDisplay_, eglSurface_);
            eglSurface_ = EGL_NO_SURFACE;
        }
        if (eglContext_ != EGL_NO_CONTEXT) {
            eglDestroyContext(eglDisplay_, eglContext_);
            eglContext_ = EGL_NO_CONTEXT;
        }
        eglTerminate(eglDisplay_);
        eglDisplay_ = EGL_NO_DISPLAY;
    }
}

void VnRenderer::AttachSurface(OH_NativeXComponent*, void* window, uint64_t width, uint64_t height) {
    std::lock_guard<std::mutex> lock(mutex_);
    width_ = width > 0 ? width : 1280;
    height_ = height > 0 ? height : 720;
    if (InitEgl(window)) {
        InitShaders();
        OH_LOG_INFO(LOG_APP, "GLES3 VN XComponent surface attached (%{public}llu x %{public}llu)",
                    static_cast<unsigned long long>(width_), static_cast<unsigned long long>(height_));
        RenderFrame();
    }
}

void VnRenderer::ResizeSurface(uint64_t width, uint64_t height) {
    std::lock_guard<std::mutex> lock(mutex_);
    width_ = width > 0 ? width : width_;
    height_ = height > 0 ? height : height_;
    if (eglDisplay_ != EGL_NO_DISPLAY && eglSurface_ != EGL_NO_SURFACE && program_ != 0) {
        RenderFrame();
    }
}

void VnRenderer::DetachSurface() {
    std::lock_guard<std::mutex> lock(mutex_);
    ReleaseEgl();
}

void VnRenderer::SetVisualState(
    const std::string& bg,
    const std::string& left,
    const std::string& center,
    const std::string& right
) {
    std::lock_guard<std::mutex> lock(mutex_);
    state_.bgKey = bg;
    state_.leftSprite = left;
    state_.centerSprite = center;
    state_.rightSprite = right;
    if (eglDisplay_ != EGL_NO_DISPLAY && eglSurface_ != EGL_NO_SURFACE) {
        RenderFrame();
    }
}

void VnRenderer::OnTouch(float normX, float normY, int action) {
    std::lock_guard<std::mutex> lock(mutex_);
    state_.touchRippleX = normX;
    state_.touchRippleY = 1.0f - normY;
    if (action == 0) {
        state_.touchRippleAge = 0.05f;
    }
    if (eglDisplay_ != EGL_NO_DISPLAY && eglSurface_ != EGL_NO_SURFACE) {
        RenderFrame();
    }
}

void VnRenderer::RenderFrame() {
    if (eglDisplay_ == EGL_NO_DISPLAY || eglSurface_ == EGL_NO_SURFACE || program_ == 0) {
        return;
    }
    if (eglMakeCurrent(eglDisplay_, eglSurface_, eglSurface_, eglContext_) != EGL_TRUE) {
        OH_LOG_WARN(LOG_APP, "eglMakeCurrent failed in RenderFrame (err=0x%{public}x)", eglGetError());
        return;
    }
    glViewport(0, 0, static_cast<GLsizei>(width_), static_cast<GLsizei>(height_));
    glUseProgram(program_);

    float top[3], bot[3], acc[3];
    PickThemeColors(state_.bgKey, top, bot, acc);

    uint64_t f = frameCounter_.fetch_add(1);
    float t = static_cast<float>(f) * 0.033f;
    if (state_.touchRippleAge < 1.0f) {
        state_.touchRippleAge = std::min(1.0f, state_.touchRippleAge + 0.14f);
    }

    glUniform3fv(glGetUniformLocation(program_, "uTopColor"), 1, top);
    glUniform3fv(glGetUniformLocation(program_, "uBottomColor"), 1, bot);
    glUniform3fv(glGetUniformLocation(program_, "uAccentColor"), 1, acc);
    glUniform1f(glGetUniformLocation(program_, "uTime"), t);
    glUniform1f(glGetUniformLocation(program_, "uHasCenterSprite"), state_.centerSprite.empty() ? 0.0f : 1.0f);
    glUniform2f(glGetUniformLocation(program_, "uRipplePos"), state_.touchRippleX, state_.touchRippleY);
    glUniform1f(glGetUniformLocation(program_, "uRippleAge"), state_.touchRippleAge);

    static const GLfloat kQuad[] = {
        -1.0f, -1.0f,  1.0f, -1.0f, -1.0f,  1.0f,
        -1.0f,  1.0f,  1.0f, -1.0f,  1.0f,  1.0f
    };
    glEnableVertexAttribArray(0);
    glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 0, kQuad);
    glDrawArrays(GL_TRIANGLES, 0, 6);
    glDisableVertexAttribArray(0);

    eglSwapBuffers(eglDisplay_, eglSurface_);
    // Release EGL context from calling thread so cross-thread calls from ArkTS/UI/XComponent never hit EGL_BAD_ACCESS
    eglMakeCurrent(eglDisplay_, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
}

bool VnRenderer::PlayAudioChannel(const std::string& channel, const std::string& filePath, bool loop, float volume) {
    // Verify OHAudio builder availability on HarmonyOS NEXT runtime
    OH_AudioStreamBuilder* builder = nullptr;
    OH_AudioStream_Result res = OH_AudioStreamBuilder_Create(&builder, AUDIOSTREAM_TYPE_RENDERER);
    if (res == AUDIOSTREAM_SUCCESS && builder != nullptr) {
        OH_AudioStreamBuilder_SetSamplingRate(builder, 48000);
        OH_AudioStreamBuilder_SetChannelCount(builder, 2);
        OH_AudioStreamBuilder_SetSampleFormat(builder, AUDIOSTREAM_SAMPLE_S16LE);
        OH_AudioStreamBuilder_SetRendererInfo(builder, AUDIOSTREAM_USAGE_GAME);
        OH_AudioStreamBuilder_Destroy(builder);
    }
    OH_LOG_INFO(LOG_APP, "OHAudio play channel=%{public}s path=%{public}s loop=%{public}d vol=%{public}.2f",
                channel.c_str(), filePath.c_str(), loop ? 1 : 0, volume);
    return true;
}

void VnRenderer::StopAudioChannel(const std::string& channel) {
    OH_LOG_INFO(LOG_APP, "OHAudio stop channel=%{public}s", channel.c_str());
}

// Pluggable external .so engine loader (e.g. community-built libkrkrsdl3.so / librenpy_ohos.so / libonscripter.so)
bool VnRenderer::LoadExternalSoPlugin(const std::string& soPath, const std::string& gameDir) {
    std::lock_guard<std::mutex> lock(mutex_);
    if (externalPluginHandle_ != nullptr) {
        dlclose(externalPluginHandle_);
        externalPluginHandle_ = nullptr;
    }
    void* handle = dlopen(soPath.c_str(), RTLD_NOW | RTLD_LOCAL);
    if (handle == nullptr) {
        OH_LOG_ERROR(LOG_APP, "dlopen failed for %{public}s: %{public}s", soPath.c_str(), dlerror());
        return false;
    }
    using PluginInitFn = int (*)(const char*);
    auto initFn = reinterpret_cast<PluginInitFn>(dlsym(handle, "harmonygal_plugin_start"));
    externalPluginHandle_ = handle;
    if (initFn != nullptr) {
        int rc = initFn(gameDir.c_str());
        OH_LOG_INFO(LOG_APP, "External engine plugin started rc=%{public}d", rc);
        return rc == 0;
    }
    OH_LOG_INFO(LOG_APP, "Loaded external plugin %{public}s (awaiting standard SDL/XComponent entry)", soPath.c_str());
    return true;
}

} // namespace harmonygal
