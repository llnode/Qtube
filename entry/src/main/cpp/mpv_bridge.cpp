#include "third_party/mpv/client.h"

#include <dlfcn.h>
#include <hilog/log.h>
#include <multimedia/player_framework/native_avcapability.h>
#include <multimedia/player_framework/native_avcodec_base.h>
#include <napi/native_api.h>

#include <algorithm>
#include <cmath>
#include <initializer_list>
#include <map>
#include <memory>
#include <string>
#include <thread>
#include <vector>

namespace {
constexpr unsigned int kLogDomain = 0;
constexpr const char* kLogTag = "QtubeMpv";

struct MpvApi {
    decltype(&mpv_create) create = nullptr;
    decltype(&mpv_initialize) initialize = nullptr;
    decltype(&mpv_terminate_destroy) terminate = nullptr;
    decltype(&mpv_set_option_string) option = nullptr;
    decltype(&mpv_set_property_async) property = nullptr;
    decltype(&mpv_command_async) command = nullptr;
    decltype(&mpv_wait_event) wait = nullptr;
    decltype(&mpv_observe_property) observe = nullptr;
    decltype(&mpv_request_log_messages) requestLogs = nullptr;
    decltype(&mpv_error_string) error = nullptr;

    bool Load()
    {
        if (!dlopen("libqtube_mpv_shim.so", RTLD_NOW | RTLD_GLOBAL)) {
            OH_LOG_Print(LOG_APP, LOG_ERROR, kLogDomain, kLogTag, "OHCodec compatibility load: %{public}s", dlerror());
            return false;
        }
        void* library = dlopen("libqtube_mpv.so", RTLD_NOW | RTLD_LOCAL);
        if (!library) {
            OH_LOG_Print(LOG_APP, LOG_ERROR, kLogDomain, kLogTag, "MPV load: %{public}s", dlerror());
            return false;
        }
        return Symbol(library, create, "mpv_create") && Symbol(library, initialize, "mpv_initialize") &&
            Symbol(library, terminate, "mpv_terminate_destroy") && Symbol(library, option, "mpv_set_option_string") &&
            Symbol(library, property, "mpv_set_property_async") && Symbol(library, command, "mpv_command_async") &&
            Symbol(library, wait, "mpv_wait_event") && Symbol(library, observe, "mpv_observe_property") &&
            Symbol(library, error, "mpv_error_string") &&
            Symbol(library, requestLogs, "mpv_request_log_messages");
    }

    template<class T>
    bool Symbol(void* library, T& target, const char* name)
    {
        target = reinterpret_cast<T>(dlsym(library, name));
        return target != nullptr;
    }
};

MpvApi mpv;
struct Player {
    mpv_handle* handle;
    double position = 0;
    int64_t droppedFrames = 0;
    int64_t decoderDroppedFrames = 0;
    bool started = false;
    bool paused = false;
    bool buffering = false;
    bool completed = false;
    int error = 0;
    int64_t height = 0;
    int64_t width = 0;
    int64_t displayHeight = 0;
    bool hdrOutput = false;
};
std::map<int32_t, Player> players;
int32_t nextPlayer = 0;

napi_value Number(napi_env env, double value)
{
    napi_value result;
    napi_create_double(env, value, &result);
    return result;
}

napi_value Boolean(napi_env env, bool value)
{
    napi_value result;
    napi_get_boolean(env, value, &result);
    return result;
}

std::string String(napi_env env, napi_value value)
{
    size_t length = 0;
    if (napi_get_value_string_utf8(env, value, nullptr, 0, &length) != napi_ok || length > 2048) {
        return {};
    }
    std::vector<char> data(length + 1);
    napi_get_value_string_utf8(env, value, data.data(), data.size(), &length);
    return std::string(data.data(), length);
}

int32_t Int(napi_env env, napi_value value)
{
    int32_t number = 0;
    napi_get_value_int32(env, value, &number);
    return number;
}

void Retire(mpv_handle* handle)
{
    int flag = 1;
    double zero = 0.0;
    mpv.property(handle, 0, "pause", MPV_FORMAT_FLAG, &flag);
    mpv.property(handle, 0, "mute", MPV_FORMAT_FLAG, &flag);
    mpv.property(handle, 0, "volume", MPV_FORMAT_DOUBLE, &zero);
    const char* stopCmd[] = {"stop", nullptr};
    mpv.command(handle, 0, stopCmd);
    std::thread([handle] { mpv.terminate(handle); }).detach();
}

bool IsPrivateDownload(const std::string& path)
{
    constexpr char folder[] = "/files/downloads/";
    const auto offset = path.rfind(folder);
    if (path.rfind("/data/storage/", 0) != 0 || offset == std::string::npos ||
        path.find("/../") != std::string::npos) {
        return false;
    }
    const auto name = path.substr(offset + sizeof(folder) - 1);
    return name.size() == 15 && name.compare(11, 4, ".mp4") == 0 &&
        name.substr(0, 11).find_first_not_of(
            "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-") == std::string::npos;
}

bool IsPrivateCachePath(const std::string& path)
{
    return path.rfind("/data/storage/", 0) == 0 && path.find("/../") == std::string::npos;
}

const char* HwDecCodecsWhitelist()
{
    static const std::string list = [] {
        const std::pair<const char*, const char*> codecs[] = {
            {OH_AVCODEC_MIMETYPE_VIDEO_AVC, "h264"},
            {OH_AVCODEC_MIMETYPE_VIDEO_HEVC, "hevc"},
            {OH_AVCODEC_MIMETYPE_VIDEO_VP8, "vp8"},
            {OH_AVCODEC_MIMETYPE_VIDEO_VP9, "vp9"},
            {OH_AVCODEC_MIMETYPE_VIDEO_AV1, "av1"}
        };
        std::string supported;
        for (const auto& [mime, name] : codecs) {
            if (mime && OH_AVCodec_GetCapabilityByCategory(mime, false, HARDWARE) != nullptr) {
                if (!supported.empty()) {
                    supported += ',';
                }
                supported += name;
            }
        }
        if (supported.empty()) {
            supported = "h264,hevc";
        }
        OH_LOG_Print(LOG_APP, LOG_INFO, kLogDomain, kLogTag, "Probed hwdec-codecs=%{public}s", supported.c_str());
        return supported;
    }();
    return list.c_str();
}

napi_value Create(napi_env env, napi_callback_info info)
{
    size_t count = 10;
    napi_value args[10];
    napi_get_cb_info(env, info, &count, args, nullptr, nullptr);
    if (count < 7) {
        return Number(env, 0);
    }
    const auto url = String(env, args[0]);
    const auto surface = String(env, args[1]);
    const bool liveHls = url.size() >= 10 && url.compare(url.size() - 10, 10, "/live.m3u8") == 0;
    if ((url.rfind("http://127.0.0.1:", 0) != 0 && !IsPrivateDownload(url)) || surface.empty() ||
        surface.find_first_not_of("0123456789") != std::string::npos) {
        return Number(env, 0);
    }
    static const bool available = mpv.Load();
    if (!available) {
        return Number(env, 0);
    }
    const bool dash = url.size() >= 4 && url.compare(url.size() - 4, 4, ".mpd") == 0;
    bool playing = true;
    napi_get_value_bool(env, args[2], &playing);
    bool hardwareDecode = true;
    napi_get_value_bool(env, args[6], &hardwareDecode);
    bool muted = false;
    if (count >= 8) {
        napi_get_value_bool(env, args[7], &muted);
    }
    const int32_t outputFrameRateLimit = count >= 9 ? Int(env, args[8]) : 0;
    const std::string shaderCacheDir = count >= 10 ? String(env, args[9]) : std::string();
    auto* handle = mpv.create();
    if (!handle) {
        return Number(env, 0);
    }
    const std::pair<const char*, const char*> options[] = {
        {"wid", surface.c_str()}, {"vo", "gpu-next"}, {"gpu-api", "vulkan"}, {"gpu-context", "ohosvk"},
        // Follow the input transfer function so SDR clips keep their SDR surface.
        {"target-colorspace-hint", "yes"}, {"target-colorspace-hint-mode", "source"},
        {"ao", "ohaudio"}, {"hwdec", hardwareDecode ? "ohcodec-copy" : "no"}, {"vd-lavc-software-fallback", "yes"},
        {"hwdec-codecs", HwDecCodecsWhitelist()},
        {"video-sync", "audio"}, {"framedrop", "vo"},
        // Lightweight libplacebo pipeline and persistent shader cache reduce startup and GPU stalls on all streams.
        {"scale", "bilinear"}, {"cscale", "bilinear"}, {"dscale", "bilinear"},
        {"dither", "no"}, {"deband", "no"},
        {"correct-downscaling", "no"}, {"linear-downscaling", "no"}, {"sigmoid-upscaling", "no"},
        {"hdr-compute-peak", "no"}, {"gpu-shader-cache", "yes"},
        // Only skip loop filter on non-reference frames so long-GOP reference frames do not accumulate corruption.
        {"vd-lavc-skiploopfilter", "nonref"},
        {"audio-buffer", "0.2"}, {"demuxer-readahead-secs", dash ? "8" : "12"}, {"network-timeout", dash ? "25" : "12"},
        {"cache", dash ? "yes" : "auto"},
        {"demuxer-lavf-o", liveHls ? "live_start_index=-3" : "live_start_index=0"}, {"hr-seek", "yes"}, {"hr-seek-demuxer-offset", dash ? "1" : "7"},
        {"pause", playing ? "no" : "yes"}, {"idle", "yes"},
        {"config", "no"}, {"load-scripts", "no"}, {"ytdl", "no"}, {"osc", "no"},
        {"input-default-bindings", "no"}, {"input-vo-keyboard", "no"},
        {"audio-display", "no"}, {"volume", muted ? "0" : "100"}
    };
    for (const auto& [name, value] : options) {
        const int result = mpv.option(handle, name, value);
        if (result < 0) {
            OH_LOG_Print(LOG_APP, LOG_WARN, kLogDomain, kLogTag, "MPV option %{public}s: %{public}s", name, mpv.error(result));
        }
    }
    if (!shaderCacheDir.empty() && IsPrivateCachePath(shaderCacheDir)) {
        mpv.option(handle, "gpu-shader-cache-dir", shaderCacheDir.c_str());
    }
    if (dash) {
        for (const auto& [name, value] : std::initializer_list<std::pair<const char*, const char*>>{
            // Limit DASH read-ahead so a denied next segment does not trigger requests far ahead of the playhead.
            {"cache-secs", "10"}, {"demuxer-max-bytes", "40MiB"}, {"demuxer-max-back-bytes", "8MiB"},
            {"demuxer-lavf-analyzeduration", "0.5"}, {"demuxer-lavf-probesize", "524288"}
        }) {
            const int result = mpv.option(handle, name, value);
            if (result < 0) {
                OH_LOG_Print(LOG_APP, LOG_WARN, kLogDomain, kLogTag, "MPV option %{public}s: %{public}s",
                    name, mpv.error(result));
            }
        }
    }
    if (outputFrameRateLimit == 30) {
        const int result = mpv.option(handle, "vf", "lavfi=[fps=30]");
        OH_LOG_Print(LOG_APP, result < 0 ? LOG_WARN : LOG_INFO, kLogDomain, kLogTag,
            "4K software output frame rate limit: %{public}s", result < 0 ? mpv.error(result) : "30 fps");
    }
    const bool rollingHls = (url.size() >= 12 && url.compare(url.size() - 12, 12, "/stream.m3u8") == 0) ||
        (url.find("/resume-") != std::string::npos && url.size() >= 5 && url.compare(url.size() - 5, 5, ".m3u8") == 0);
    if (rollingHls || liveHls) {
        // These playlists already identify the tracks. Avoid reading several segments just to probe them.
        mpv.option(handle, "demuxer-lavf-analyzeduration", liveHls ? "1.2" : "0.3");
    }
    if (rollingHls) {
        mpv.option(handle, "demuxer-lavf-probesize", "262144");
        // The relay already includes the keyframe preroll for exact resume and seek.
        mpv.option(handle, "hr-seek-demuxer-offset", "0");
    }
    double offset = 0;
    if (napi_get_value_double(env, args[3], &offset) == napi_ok && std::isfinite(offset) && offset > 0) {
        mpv.option(handle, "start", std::to_string(offset).c_str());
    }
    const int width = Int(env, args[4]);
    const int height = Int(env, args[5]);
    if (width > 0 && height > 0) {
        const auto size = std::to_string(width) + "x" + std::to_string(height);
        mpv.option(handle, "ohos-surface-size", size.c_str());
    }
    const int status = mpv.initialize(handle);
    if (status < 0) {
        OH_LOG_Print(LOG_APP, LOG_ERROR, kLogDomain, kLogTag, "MPV initialize: %{public}s", mpv.error(status));
        Retire(handle);
        return Number(env, 0);
    }
    mpv.requestLogs(handle, "warn");
    mpv.observe(handle, 1, "time-pos", MPV_FORMAT_DOUBLE);
    mpv.observe(handle, 2, "pause", MPV_FORMAT_FLAG);
    mpv.observe(handle, 3, "paused-for-cache", MPV_FORMAT_FLAG);
    mpv.observe(handle, 4, "frame-drop-count", MPV_FORMAT_INT64);
    mpv.observe(handle, 5, "hwdec-current", MPV_FORMAT_STRING);
    mpv.observe(handle, 6, "height", MPV_FORMAT_INT64);
    mpv.observe(handle, 7, "dwidth", MPV_FORMAT_INT64);
    mpv.observe(handle, 8, "dheight", MPV_FORMAT_INT64);
    mpv.observe(handle, 9, "video-params/gamma", MPV_FORMAT_STRING);
    mpv.observe(handle, 10, "video-out-params/gamma", MPV_FORMAT_STRING);
    mpv.observe(handle, 11, "decoder-frame-drop-count", MPV_FORMAT_INT64);
    mpv.observe(handle, 12, "audio-out-params/samplerate", MPV_FORMAT_INT64);
    mpv.observe(handle, 13, "volume", MPV_FORMAT_DOUBLE);
    mpv.observe(handle, 14, "mute", MPV_FORMAT_FLAG);
    const char* command[] = {"loadfile", url.c_str(), "replace", nullptr};
    const int queued = mpv.command(handle, 1, command);
    if (queued < 0) {
        Retire(handle);
        return Number(env, 0);
    }
    const int32_t id = ++nextPlayer;
    players.emplace(id, Player {handle, 0, 0, 0, false, !playing});
    return Number(env, id);
}

void ReadProperty(Player& player, const mpv_event_property* property, uint64_t id)
{
    if (!property->data) {
        return;
    }
    if (id == 1 && property->format == MPV_FORMAT_DOUBLE) {
        player.position = std::max(0.0, *static_cast<double*>(property->data));
    } else if (id == 2 && property->format == MPV_FORMAT_FLAG) {
        player.paused = *static_cast<int*>(property->data) != 0;
    } else if (id == 3 && property->format == MPV_FORMAT_FLAG) {
        player.buffering = *static_cast<int*>(property->data) != 0;
    } else if (id == 4 && property->format == MPV_FORMAT_INT64) {
        player.droppedFrames = *static_cast<int64_t*>(property->data);
    } else if (id == 5 && property->format == MPV_FORMAT_STRING) {
        const auto* mode = *static_cast<char**>(property->data);
        OH_LOG_Print(LOG_APP, LOG_INFO, kLogDomain, kLogTag, "Decoder %{public}s", mode ? mode : "unknown");
    } else if (id == 6 && property->format == MPV_FORMAT_INT64) {
        player.height = *static_cast<int64_t*>(property->data);
        OH_LOG_Print(LOG_APP, LOG_INFO, kLogDomain, kLogTag, "Video height %{public}lld px",
            static_cast<long long>(player.height));
    } else if (id == 7 && property->format == MPV_FORMAT_INT64) {
        player.width = *static_cast<int64_t*>(property->data);
    } else if (id == 8 && property->format == MPV_FORMAT_INT64) {
        player.displayHeight = *static_cast<int64_t*>(property->data);
    } else if (id == 11 && property->format == MPV_FORMAT_INT64) {
        player.decoderDroppedFrames = *static_cast<int64_t*>(property->data);
    } else if (id == 12 && property->format == MPV_FORMAT_INT64) {
        OH_LOG_Print(LOG_APP, LOG_INFO, kLogDomain, kLogTag, "Audio output %{public}lld Hz",
            static_cast<long long>(*static_cast<int64_t*>(property->data)));
    } else if (id == 13 && property->format == MPV_FORMAT_DOUBLE) {
        OH_LOG_Print(LOG_APP, LOG_INFO, kLogDomain, kLogTag, "Audio volume %{public}.0f",
            *static_cast<double*>(property->data));
    } else if (id == 14 && property->format == MPV_FORMAT_FLAG) {
        OH_LOG_Print(LOG_APP, LOG_INFO, kLogDomain, kLogTag, "Audio mute %{public}d", *static_cast<int*>(property->data));
    } else if ((id == 9 || id == 10) && property->format == MPV_FORMAT_STRING) {
        const char* transfer = *static_cast<char**>(property->data);
        if (id == 10) {
            player.hdrOutput = transfer && (std::string(transfer) == "pq" || std::string(transfer) == "hlg");
        }
        if (transfer) {
            OH_LOG_Print(LOG_APP, LOG_INFO, kLogDomain, kLogTag, "Video %{public}s transfer %{public}s",
                id == 9 ? "source" : "output", transfer);
        }
    }
}

void Drain(Player& player)
{
    for (int count = 0; count < 1024; ++count) {
        const auto* event = mpv.wait(player.handle, 0);
        if (event->event_id == MPV_EVENT_NONE) {
            break;
        }
        if (event->event_id == MPV_EVENT_PROPERTY_CHANGE) {
            ReadProperty(player, static_cast<mpv_event_property*>(event->data), event->reply_userdata);
        } else if (event->event_id == MPV_EVENT_LOG_MESSAGE) {
            const auto* log = static_cast<mpv_event_log_message*>(event->data);
            if (log && log->prefix && log->text && std::string(log->text).find("://") == std::string::npos) {
                const std::string prefix(log->prefix);
                if (prefix == "vd") {
                    OH_LOG_Print(LOG_APP, LOG_INFO, kLogDomain, kLogTag, "Decoder detail %{public}s", log->text);
                } else if (prefix == "ao" || prefix.rfind("ao/", 0) == 0 || prefix == "ad") {
                    OH_LOG_Print(LOG_APP, LOG_WARN, kLogDomain, kLogTag, "Audio detail [%{public}s] %{public}s",
                        log->prefix, log->text);
                }
            }
        } else if (event->event_id == MPV_EVENT_PLAYBACK_RESTART) {
            player.started = true;
        } else if (event->event_id == MPV_EVENT_END_FILE) {
            const auto* end = static_cast<mpv_event_end_file*>(event->data);
            player.completed = end->reason == MPV_END_FILE_REASON_EOF;
            player.error = end->reason == MPV_END_FILE_REASON_ERROR ? end->error : 0;
        } else if (event->event_id == MPV_EVENT_COMMAND_REPLY && event->reply_userdata == 1 && event->error < 0) {
            player.error = event->error;
        }
    }
}

napi_value Poll(napi_env env, napi_callback_info info)
{
    size_t count = 1;
    napi_value args[1];
    napi_value result;
    napi_create_object(env, &result);
    napi_get_cb_info(env, info, &count, args, nullptr, nullptr);
    const auto it = players.find(count ? Int(env, args[0]) : 0);
    if (it == players.end()) {
        napi_set_named_property(env, result, "error", Number(env, -1));
        return result;
    }
    auto& player = it->second;
    Drain(player);
    napi_set_named_property(env, result, "position", Number(env, player.position));
    napi_set_named_property(env, result, "started", Boolean(env, player.started));
    napi_set_named_property(env, result, "paused", Boolean(env, player.paused));
    napi_set_named_property(env, result, "buffering", Boolean(env, player.buffering));
    napi_set_named_property(env, result, "completed", Boolean(env, player.completed));
    napi_set_named_property(env, result, "droppedFrames", Number(env, player.droppedFrames));
    napi_set_named_property(env, result, "decoderDroppedFrames", Number(env, player.decoderDroppedFrames));
    napi_set_named_property(env, result, "height", Number(env, player.height));
    napi_set_named_property(env, result, "hdrOutput", Boolean(env, player.hdrOutput));
    const double aspect = player.displayHeight > 0 ? static_cast<double>(player.width) / player.displayHeight : 0;
    napi_set_named_property(env, result, "aspect", Number(env, aspect));
    napi_set_named_property(env, result, "error", Number(env, player.error));
    return result;
}

napi_value Playing(napi_env env, napi_callback_info info)
{
    size_t count = 2;
    napi_value args[2];
    napi_get_cb_info(env, info, &count, args, nullptr, nullptr);
    const auto it = players.find(count == 2 ? Int(env, args[0]) : 0);
    bool playing = false;
    if (it == players.end() || napi_get_value_bool(env, args[1], &playing) != napi_ok) {
        return Boolean(env, false);
    }
    int pause = playing ? 0 : 1;
    return Boolean(env, mpv.property(it->second.handle, 0, "pause", MPV_FORMAT_FLAG, &pause) >= 0);
}

napi_value SetVolume(napi_env env, napi_callback_info info)
{
    size_t count = 2;
    napi_value args[2];
    napi_get_cb_info(env, info, &count, args, nullptr, nullptr);
    const auto it = players.find(count == 2 ? Int(env, args[0]) : 0);
    double volume = 0;
    if (it == players.end() || napi_get_value_double(env, args[1], &volume) != napi_ok ||
        !std::isfinite(volume) || volume < 0 || volume > 100) {
        return Boolean(env, false);
    }
    return Boolean(env, mpv.property(it->second.handle, 0, "volume", MPV_FORMAT_DOUBLE, &volume) >= 0);
}

napi_value SetSpeed(napi_env env, napi_callback_info info)
{
    size_t count = 2;
    napi_value args[2];
    napi_get_cb_info(env, info, &count, args, nullptr, nullptr);
    const auto it = players.find(count == 2 ? Int(env, args[0]) : 0);
    double speed = 0;
    if (it == players.end() || napi_get_value_double(env, args[1], &speed) != napi_ok ||
        !std::isfinite(speed) || speed < 0.5 || speed > 2) {
        return Boolean(env, false);
    }
    return Boolean(env, mpv.property(it->second.handle, 0, "speed", MPV_FORMAT_DOUBLE, &speed) >= 0);
}

napi_value Resize(napi_env env, napi_callback_info info)
{
    size_t count = 3;
    napi_value args[3];
    napi_get_cb_info(env, info, &count, args, nullptr, nullptr);
    const auto it = players.find(count == 3 ? Int(env, args[0]) : 0);
    if (it == players.end()) {
        return Boolean(env, false);
    }
    const int width = Int(env, args[1]);
    const int height = Int(env, args[2]);
    if (width <= 0 || height <= 0) {
        return Boolean(env, false);
    }
    const auto size = std::to_string(width) + "x" + std::to_string(height);
    const char* value = size.c_str();
    const int status = mpv.property(it->second.handle, 2, "ohos-surface-size", MPV_FORMAT_STRING, &value);
    if (status >= 0) {
        OH_LOG_Print(LOG_APP, LOG_INFO, kLogDomain, kLogTag, "Surface layout %{public}s", value);
    }
    return Boolean(env, status >= 0);
}

napi_value SetCover(napi_env env, napi_callback_info info)
{
    size_t count = 2;
    napi_value args[2];
    napi_get_cb_info(env, info, &count, args, nullptr, nullptr);
    const auto it = players.find(count == 2 ? Int(env, args[0]) : 0);
    bool enabled = false;
    if (it == players.end() || napi_get_value_bool(env, args[1], &enabled) != napi_ok) {
        return Boolean(env, false);
    }
    double panscan = enabled ? 1.0 : 0.0;
    return Boolean(env, mpv.property(it->second.handle, 3, "panscan", MPV_FORMAT_DOUBLE, &panscan) >= 0);
}

napi_value SetZoom(napi_env env, napi_callback_info info)
{
    size_t count = 2;
    napi_value args[2];
    napi_get_cb_info(env, info, &count, args, nullptr, nullptr);
    const auto it = players.find(count == 2 ? Int(env, args[0]) : 0);
    double zoom = 0;
    if (it == players.end() || napi_get_value_double(env, args[1], &zoom) != napi_ok ||
        !std::isfinite(zoom) || zoom < 0 || zoom > 2) {
        return Boolean(env, false);
    }
    return Boolean(env, mpv.property(it->second.handle, 0, "video-zoom", MPV_FORMAT_DOUBLE, &zoom) >= 0);
}

napi_value SetVideoOutput(napi_env env, napi_callback_info info)
{
    size_t count = 2;
    napi_value args[2];
    napi_get_cb_info(env, info, &count, args, nullptr, nullptr);
    const auto it = players.find(count == 2 ? Int(env, args[0]) : 0);
    bool enabled = true;
    if (it == players.end() || napi_get_value_bool(env, args[1], &enabled) != napi_ok) {
        return Boolean(env, false);
    }
    const char* value = enabled ? "auto" : "no";
    const int status = mpv.property(it->second.handle, 0, "vid", MPV_FORMAT_STRING, &value);
    if (status >= 0) {
        OH_LOG_Print(LOG_APP, LOG_INFO, kLogDomain, kLogTag, "Video output vid=%{public}s", value);
    }
    return Boolean(env, status >= 0);
}

napi_value Seek(napi_env env, napi_callback_info info)
{
    size_t count = 2;
    napi_value args[2];
    napi_get_cb_info(env, info, &count, args, nullptr, nullptr);
    const auto it = players.find(count == 2 ? Int(env, args[0]) : 0);
    double seconds = 0;
    if (it == players.end() || napi_get_value_double(env, args[1], &seconds) != napi_ok ||
        !std::isfinite(seconds) || seconds < 0) {
        return Boolean(env, false);
    }
    const auto target = std::to_string(seconds);
    const char* command[] = {"seek", target.c_str(), "absolute", nullptr};
    return Boolean(env, mpv.command(it->second.handle, 0, command) >= 0);
}

napi_value Release(napi_env env, napi_callback_info info)
{
    size_t count = 1;
    napi_value args[1];
    napi_get_cb_info(env, info, &count, args, nullptr, nullptr);
    const auto it = players.find(count ? Int(env, args[0]) : 0);
    if (it != players.end()) {
        Retire(it->second.handle);
        players.erase(it);
    }
    return Boolean(env, true);
}

napi_value SupportsVideoHardware(napi_env env, napi_callback_info info)
{
    size_t count = 4;
    napi_value args[4];
    napi_get_cb_info(env, info, &count, args, nullptr, nullptr);
    if (count != 4) {
        return Boolean(env, false);
    }
    const auto codec = String(env, args[0]);
    const char* mime = nullptr;
    if (codec == "av1") {
        mime = OH_AVCODEC_MIMETYPE_VIDEO_AV1;
    } else if (codec == "vp9") {
        mime = OH_AVCODEC_MIMETYPE_VIDEO_VP9;
    } else if (codec == "hevc") {
        mime = OH_AVCODEC_MIMETYPE_VIDEO_HEVC;
    } else if (codec == "avc") {
        mime = OH_AVCODEC_MIMETYPE_VIDEO_AVC;
    }
    auto* cap = mime ? OH_AVCodec_GetCapabilityByCategory(mime, false, HARDWARE) : nullptr;
    const bool supported = cap && OH_AVCapability_AreVideoSizeAndFrameRateSupported(cap, Int(env, args[1]),
        Int(env, args[2]), Int(env, args[3]));
    return Boolean(env, supported);
}

napi_value Register(napi_env env, napi_value exports)
{
    napi_property_descriptor bindings[] = {
        {"supportsVideoHardware", nullptr, SupportsVideoHardware, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"create", nullptr, Create, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"poll", nullptr, Poll, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setPlaying", nullptr, Playing, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setVolume", nullptr, SetVolume, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setSpeed", nullptr, SetSpeed, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"resize", nullptr, Resize, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setCover", nullptr, SetCover, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setZoom", nullptr, SetZoom, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setVideoOutput", nullptr, SetVideoOutput, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"seek", nullptr, Seek, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"release", nullptr, Release, nullptr, nullptr, nullptr, napi_default, nullptr}
    };
    napi_define_properties(env, exports, sizeof(bindings) / sizeof(*bindings), bindings);
    return exports;
}
} // namespace

static napi_module module = {
    1, 0, nullptr, Register, "qtube_player", nullptr, {nullptr}
};

extern "C" __attribute__((constructor)) void RegisterQtubePlayer()
{
    napi_module_register(&module);
}
