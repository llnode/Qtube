#pragma once

#include <algorithm>
#include <cstdint>
#include <limits>

#if !defined(QMEDIAKIT_HOST_TEST)
#include <EGL/egl.h>
#include <GLES3/gl3.h>
#include <native_window/external_window.h>
#endif

namespace qmediakit {

static constexpr int kMaxVideoDimension = 16384;

/**
 * Decoder-agnostic planar I420 (YUV420p) frame descriptor.
 * Compatible with Widevine CDM software video frames, FFmpeg AVFrame, or OHCodec buffers.
 */
struct Yuv420Planes {
    const uint8_t* data = nullptr;
    uint32_t dataSize = 0;
    int width = 0;
    int height = 0;
    uint32_t yOffset = 0;
    uint32_t uOffset = 0;
    uint32_t vOffset = 0;
    uint32_t yStride = 0;
    uint32_t uStride = 0;
    uint32_t vStride = 0;
};

/**
 * Overflow-safe plane bounds & GL_UNPACK_ROW_LENGTH stride validator.
 * Rejects stride == 0, stride < planeWidth, stride > INT32_MAX, and any uint64 offset/size overflow.
 */
inline bool ValidateYuvPlaneBounds(uint32_t offset,
                                   uint32_t planeWidth,
                                   uint32_t planeHeight,
                                   uint32_t stride,
                                   uint32_t dataSize) {
    constexpr uint32_t kMaxStride = static_cast<uint32_t>(std::numeric_limits<int32_t>::max());
    if (planeWidth == 0U || planeHeight == 0U || stride < planeWidth || stride > kMaxStride) {
        return false;
    }
    if (offset > dataSize) {
        return false;
    }
    const uint64_t rowsMinusOne = static_cast<uint64_t>(planeHeight - 1U);
    const uint64_t stride64 = static_cast<uint64_t>(stride);
    const uint64_t width64 = static_cast<uint64_t>(planeWidth);
    if (rowsMinusOne > 0U &&
        stride64 > (std::numeric_limits<uint64_t>::max() - width64) / rowsMinusOne) {
        return false;
    }
    const uint64_t requiredBytes = rowsMinusOne * stride64 + width64;
    const uint64_t availableBytes = static_cast<uint64_t>(dataSize) - static_cast<uint64_t>(offset);
    return requiredBytes <= availableBytes;
}

/**
 * Validates full I420 Y/U/V dimensions, strides, and backing buffer bounds prior to GL upload.
 */
inline bool ValidateYuv420Planes(const Yuv420Planes& p) {
    if (!p.data || p.dataSize == 0U) {
        return false;
    }
    if (p.width <= 0 || p.height <= 0 ||
        p.width > kMaxVideoDimension || p.height > kMaxVideoDimension) {
        return false;
    }
    const uint32_t w = static_cast<uint32_t>(p.width);
    const uint32_t h = static_cast<uint32_t>(p.height);
    const uint32_t cw = (w + 1U) / 2U;
    const uint32_t ch = (h + 1U) / 2U;

    return ValidateYuvPlaneBounds(p.yOffset, w, h, p.yStride, p.dataSize) &&
           ValidateYuvPlaneBounds(p.uOffset, cw, ch, p.uStride, p.dataSize) &&
           ValidateYuvPlaneBounds(p.vOffset, cw, ch, p.vStride, p.dataSize);
}

#if !defined(QMEDIAKIT_HOST_TEST)

/**
 * HarmonyOS OpenGL ES 3.0 BT.709 Limited-Range I420 -> RGBA Surface Renderer.
 * Handles arbitrary per-plane strides via GL_UNPACK_ROW_LENGTH and fit/cover NDC scaling.
 */
class GlesYuvRenderer {
public:
    GlesYuvRenderer() = default;
    ~GlesYuvRenderer() { Detach(); }

    GlesYuvRenderer(const GlesYuvRenderer&) = delete;
    GlesYuvRenderer& operator=(const GlesYuvRenderer&) = delete;

    bool Attach(uint64_t surfaceId, int surfW, int surfH) {
        Detach();
        if (surfaceId == 0) return false;
        int32_t ret = OH_NativeWindow_CreateNativeWindowFromSurfaceId(surfaceId, &nativeWin_);
        if (ret != 0 || !nativeWin_) {
            nativeWin_ = nullptr;
            return false;
        }
        surfaceW_ = surfW > 0 ? surfW : 1280;
        surfaceH_ = surfH > 0 ? surfH : 720;
        OH_NativeWindow_NativeWindowHandleOpt(nativeWin_, SET_BUFFER_GEOMETRY, surfaceW_, surfaceH_);

        display_ = eglGetDisplay(EGL_DEFAULT_DISPLAY);
        if (display_ == EGL_NO_DISPLAY) {
            Detach();
            return false;
        }
        EGLint major = 0, minor = 0;
        if (!eglInitialize(display_, &major, &minor)) {
            Detach();
            return false;
        }

        const EGLint cfgAttribs[] = {
            EGL_SURFACE_TYPE, EGL_WINDOW_BIT,
            EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT,
            EGL_RED_SIZE, 8,
            EGL_GREEN_SIZE, 8,
            EGL_BLUE_SIZE, 8,
            EGL_ALPHA_SIZE, 8,
            EGL_NONE
        };
        EGLConfig config = nullptr;
        EGLint numConfigs = 0;
        if (!eglChooseConfig(display_, cfgAttribs, &config, 1, &numConfigs) || numConfigs < 1) {
            Detach();
            return false;
        }

        const EGLint ctxAttribs[] = {EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE};
        context_ = eglCreateContext(display_, config, EGL_NO_CONTEXT, ctxAttribs);
        if (context_ == EGL_NO_CONTEXT) {
            Detach();
            return false;
        }

        surface_ = eglCreateWindowSurface(display_, config,
                                          reinterpret_cast<EGLNativeWindowType>(nativeWin_), nullptr);
        if (surface_ == EGL_NO_SURFACE) {
            Detach();
            return false;
        }

        if (eglMakeCurrent(display_, surface_, surface_, context_) != EGL_TRUE) {
            Detach();
            return false;
        }

        eglSwapInterval(display_, 1);
        if (!InitShaders()) {
            Detach();
            return false;
        }
        glGenTextures(3, tex_);
        for (int i = 0; i < 3; ++i) {
            glBindTexture(GL_TEXTURE_2D, tex_[i]);
            glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
            glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
            glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
            glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
        }
        ready_ = true;
        ClearBlack();
        return true;
    }

    void Resize(int w, int h) {
        if (w <= 0 || h <= 0) return;
        surfaceW_ = w;
        surfaceH_ = h;
        if (nativeWin_) {
            OH_NativeWindow_NativeWindowHandleOpt(nativeWin_, SET_BUFFER_GEOMETRY, surfaceW_, surfaceH_);
        }
    }

    void SetCoverMode(bool cover) { coverMode_ = cover; }

    void ClearBlack() {
        if (!ready_) return;
        EGLint ew = surfaceW_, eh = surfaceH_;
        eglQuerySurface(display_, surface_, EGL_WIDTH, &ew);
        eglQuerySurface(display_, surface_, EGL_HEIGHT, &eh);
        glViewport(0, 0, ew > 0 ? ew : surfaceW_, eh > 0 ? eh : surfaceH_);
        glClearColor(0.0f, 0.0f, 0.0f, 1.0f);
        glClear(GL_COLOR_BUFFER_BIT);
        eglSwapBuffers(display_, surface_);
    }

    bool RenderPlanes(const Yuv420Planes& p) {
        if (!ready_ || !ValidateYuv420Planes(p)) return false;
        const int w = p.width;
        const int h = p.height;
        const int cw = (w + 1) / 2;
        const int ch = (h + 1) / 2;

        EGLint ew = surfaceW_, eh = surfaceH_;
        eglQuerySurface(display_, surface_, EGL_WIDTH, &ew);
        eglQuerySurface(display_, surface_, EGL_HEIGHT, &eh);
        if (ew <= 0) ew = surfaceW_;
        if (eh <= 0) eh = surfaceH_;

        glViewport(0, 0, ew, eh);
        glClearColor(0.0f, 0.0f, 0.0f, 1.0f);
        glClear(GL_COLOR_BUFFER_BIT);

        const bool realloc = (w != texW_ || h != texH_);
        glPixelStorei(GL_UNPACK_ALIGNMENT, 1);

        auto uploadPlane = [&](int idx, GLuint texId, const uint8_t* ptr, int pw, int ph, uint32_t stride) {
            glActiveTexture(GL_TEXTURE0 + idx);
            glBindTexture(GL_TEXTURE_2D, texId);
            glPixelStorei(GL_UNPACK_ROW_LENGTH, static_cast<GLint>(stride));
            if (realloc) {
                glTexImage2D(GL_TEXTURE_2D, 0, GL_R8, pw, ph, 0, GL_RED, GL_UNSIGNED_BYTE, ptr);
            } else {
                glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, pw, ph, GL_RED, GL_UNSIGNED_BYTE, ptr);
            }
        };

        uploadPlane(0, tex_[0], p.data + p.yOffset, w, h, p.yStride);
        uploadPlane(1, tex_[1], p.data + p.uOffset, cw, ch, p.uStride);
        uploadPlane(2, tex_[2], p.data + p.vOffset, cw, ch, p.vStride);
        glPixelStorei(GL_UNPACK_ROW_LENGTH, 0);
        texW_ = w;
        texH_ = h;

        const float videoAsp = static_cast<float>(w) / static_cast<float>(h);
        const float surfAsp = static_cast<float>(ew) / static_cast<float>(eh);
        float sx = 1.0f, sy = 1.0f;
        if (coverMode_) {
            if (surfAsp > videoAsp) sy = surfAsp / videoAsp;
            else sx = videoAsp / surfAsp;
        } else {
            if (surfAsp > videoAsp) sx = videoAsp / surfAsp;
            else sy = surfAsp / videoAsp;
        }

        const GLfloat verts[] = {
            -sx, -sy, 0.0f, 1.0f,
             sx, -sy, 1.0f, 1.0f,
            -sx,  sy, 0.0f, 0.0f,
             sx,  sy, 1.0f, 0.0f
        };

        glUseProgram(program_);
        glUniform1i(uTexY_, 0);
        glUniform1i(uTexU_, 1);
        glUniform1i(uTexV_, 2);

        glEnableVertexAttribArray(0);
        glEnableVertexAttribArray(1);
        glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 4 * sizeof(GLfloat), verts);
        glVertexAttribPointer(1, 2, GL_FLOAT, GL_FALSE, 4 * sizeof(GLfloat), verts + 2);
        glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
        glDisableVertexAttribArray(0);
        glDisableVertexAttribArray(1);

        return eglSwapBuffers(display_, surface_) == EGL_TRUE;
    }

    void Detach() {
        ready_ = false;
        texW_ = 0;
        texH_ = 0;
        if (display_ != EGL_NO_DISPLAY) {
            if (context_ != EGL_NO_CONTEXT && surface_ != EGL_NO_SURFACE) {
                if (eglMakeCurrent(display_, surface_, surface_, context_) == EGL_TRUE) {
                    if (tex_[0]) {
                        glDeleteTextures(3, tex_);
                        tex_[0] = tex_[1] = tex_[2] = 0;
                    }
                    if (program_) {
                        glDeleteProgram(program_);
                        program_ = 0;
                    }
                }
            }
            eglMakeCurrent(display_, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
            if (surface_ != EGL_NO_SURFACE) {
                eglDestroySurface(display_, surface_);
                surface_ = EGL_NO_SURFACE;
            }
            if (context_ != EGL_NO_CONTEXT) {
                eglDestroyContext(display_, context_);
                context_ = EGL_NO_CONTEXT;
            }
            // Never call eglTerminate(display_): EGL_DEFAULT_DISPLAY is shared process-wide,
            // and terminating it invalidates every other active player / UI EGL surface.
            display_ = EGL_NO_DISPLAY;
        }
        tex_[0] = tex_[1] = tex_[2] = 0;
        program_ = 0;
        if (nativeWin_) {
            OH_NativeWindow_DestroyNativeWindow(nativeWin_);
            nativeWin_ = nullptr;
        }
    }

    bool IsReady() const { return ready_; }

private:
    bool InitShaders() {
        static const char* kVert = R"(#version 300 es
            layout(location = 0) in vec2 aPos;
            layout(location = 1) in vec2 aTex;
            out vec2 vTex;
            void main() {
                gl_Position = vec4(aPos, 0.0, 1.0);
                vTex = aTex;
            }
        )";
        static const char* kFrag = R"(#version 300 es
            precision mediump float;
            in vec2 vTex;
            uniform sampler2D uTexY;
            uniform sampler2D uTexU;
            uniform sampler2D uTexV;
            out vec4 fragColor;
            void main() {
                float y = (texture(uTexY, vTex).r - 0.062745) * 1.164384;
                float u = texture(uTexU, vTex).r - 0.501961;
                float v = texture(uTexV, vTex).r - 0.501961;
                float r = y + 1.792741 * v;
                float g = y - 0.213249 * u - 0.532909 * v;
                float b = y + 2.112402 * u;
                fragColor = vec4(clamp(vec3(r, g, b), 0.0, 1.0), 1.0);
            }
        )";

        auto compile = [](GLenum type, const char* src) -> GLuint {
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
        };

        GLuint vs = compile(GL_VERTEX_SHADER, kVert);
        GLuint fs = compile(GL_FRAGMENT_SHADER, kFrag);
        if (!vs || !fs) {
            if (vs) glDeleteShader(vs);
            if (fs) glDeleteShader(fs);
            return false;
        }
        program_ = glCreateProgram();
        glAttachShader(program_, vs);
        glAttachShader(program_, fs);
        glLinkProgram(program_);
        glDeleteShader(vs);
        glDeleteShader(fs);

        GLint linked = 0;
        glGetProgramiv(program_, GL_LINK_STATUS, &linked);
        if (!linked) {
            glDeleteProgram(program_);
            program_ = 0;
            return false;
        }
        uTexY_ = glGetUniformLocation(program_, "uTexY");
        uTexU_ = glGetUniformLocation(program_, "uTexU");
        uTexV_ = glGetUniformLocation(program_, "uTexV");
        return true;
    }

    OHNativeWindow* nativeWin_ = nullptr;
    EGLDisplay display_ = EGL_NO_DISPLAY;
    EGLContext context_ = EGL_NO_CONTEXT;
    EGLSurface surface_ = EGL_NO_SURFACE;
    GLuint program_ = 0;
    GLuint tex_[3] = {0, 0, 0};
    GLint uTexY_ = -1;
    GLint uTexU_ = -1;
    GLint uTexV_ = -1;
    int surfaceW_ = 0;
    int surfaceH_ = 0;
    int texW_ = 0;
    int texH_ = 0;
    bool coverMode_ = false;
    bool ready_ = false;
};

#endif  // !defined(QMEDIAKIT_HOST_TEST)

}  // namespace qmediakit
