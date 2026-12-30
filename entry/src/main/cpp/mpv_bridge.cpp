#include "third_party/mpv/client.h"
#include "yt_stream_engine.hpp"

#include <dlfcn.h>
#include <unistd.h>
#include <hilog/log.h>
#include <multimedia/player_framework/native_avcapability.h>
#include <multimedia/player_framework/native_avcodec_base.h>
#include <napi/native_api.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <deque>
#include <future>
#include <initializer_list>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

namespace {
constexpr unsigned int kLogDomain = 0;
constexpr const char* kLogTag = "QtubeMpv";

struct MpvApi {
    decltype(&mpv_create) create = nullptr;
    decltype(&mpv_initialize) initialize = nullptr;
    decltype(&mpv_terminate_destroy) terminate = nullptr;
    decltype(&mpv_set_option_string) option = nullptr;
    decltype(&mpv_set_option) optionNode = nullptr;
    decltype(&mpv_set_property) propertySync = nullptr;
    decltype(&mpv_set_property_async) property = nullptr;
    decltype(&mpv_get_property) getProperty = nullptr;
    decltype(&mpv_command_async) command = nullptr;
    decltype(&mpv_wait_event) wait = nullptr;
    decltype(&mpv_wakeup) wakeup = nullptr;
    decltype(&mpv_observe_property) observe = nullptr;
    decltype(&mpv_request_log_messages) requestLogs = nullptr;
    decltype(&mpv_error_string) error = nullptr;
    qtube_stream::mpv_stream_cb_add_ro_fn streamCbAddRo = nullptr;

    bool Load()
    {
        void* library = dlopen("libqtube_mpv.so", RTLD_LAZY | RTLD_LOCAL);
        if (!library) {
            OH_LOG_Print(LOG_APP, LOG_ERROR, kLogDomain, kLogTag, "MPV load: %{public}s", dlerror());
            return false;
        }
        Symbol(library, streamCbAddRo, "mpv_stream_cb_add_ro");
        Symbol(library, getProperty, "mpv_get_property");
        Symbol(library, wakeup, "mpv_wakeup");
        return Symbol(library, create, "mpv_create") && Symbol(library, initialize, "mpv_initialize") &&
            Symbol(library, terminate, "mpv_terminate_destroy") && Symbol(library, option, "mpv_set_option_string") &&
            Symbol(library, optionNode, "mpv_set_option") && Symbol(library, propertySync, "mpv_set_property") &&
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
std::once_flag mpvLoadOnce;
bool mpvLoadedOk = false;

bool EnsureMpvLoaded()
{
    std::call_once(mpvLoadOnce, [] {
        mpvLoadedOk = mpv.Load();
    });
    return mpvLoadedOk;
}

std::once_flag mpvPreloadOnce;

struct Player {
    mpv_handle* handle = nullptr;
    std::string surface;
    std::mutex stateMutex;
    double position = 0;
    double lastTimePos = -1;
    int64_t droppedFrames = 0;
    int64_t decoderDroppedFrames = 0;
    double avsync = 0;
    double audioDelay = 0;
    bool started = false;
    bool videoOutputEnabled = true;
    bool paused = false;
    bool buffering = false;
    bool seeking = false;
    bool seekReplyReceived = false;
    bool seekRestartSeen = false;
    double preSeekPosition = 0;
    uint64_t activeSeekId = 0;
    std::chrono::steady_clock::time_point seekStartedAt {};
    bool completed = false;
    bool replacingMedia = false;
    std::string pendingAudioUrl;
    int error = 0;
    int64_t height = 0;
    int64_t width = 0;
    int64_t displayHeight = 0;
    int surfaceWidth = 0;
    int surfaceHeight = 0;
    bool hdrOutput = false;
    bool hdrSource = false;
    std::string srcGamma;
    bool hardwareDecodeRequested = false;
    bool hwdecFallbackTriggered = false;
    bool swFramedropApplied = false;
    std::string hwdecCurrent;
    bool sw4kFpsCapped = false;
    double dropSampleStartPos = -1.0;
    int64_t dropSampleBaseline = 0;

    // Dedicated C++ event wakeup loop & coalesced ArkTS push notification
    std::atomic<bool> stopping {false};
    std::thread eventThread;
    std::mutex tsfnMutex;
    napi_threadsafe_function notifyTsfn = nullptr;
    std::atomic<bool> notifyQueued {false};
};

std::map<int32_t, std::shared_ptr<Player>> players;
int32_t nextPlayer = 0;
uint64_t nextSeekReplyId = 100;

struct RetireTask {
    std::shared_ptr<Player> player;
    napi_threadsafe_function tsfn = nullptr;
    mpv_handle* rawHandle = nullptr;
    std::string surface;
    uint64_t seq = 0;
    std::shared_ptr<std::promise<void>> done;
};

// Heap-allocated immortal retire coordinator so background teardown never races static destructors on process exit.
struct RetireCoordinator {
    std::mutex mutex;
    std::condition_variable cv;
    std::deque<RetireTask> queue;
    std::unordered_map<std::string, std::vector<std::pair<uint64_t, std::shared_future<void>>>> bySurface;
    uint64_t nextSeq = 0;
    bool started = false;

    static RetireCoordinator& Instance()
    {
        static auto* instance = new RetireCoordinator();
        return *instance;
    }

    void EnsureStartedLocked()
    {
        if (started) {
            return;
        }
        started = true;
        std::thread([this] {
            for (;;) {
                RetireTask task;
                {
                    std::unique_lock<std::mutex> lock(mutex);
                    cv.wait(lock, [this] { return !queue.empty(); });
                    task = std::move(queue.front());
                    queue.pop_front();
                }
                if (task.player) {
                    task.player->stopping.store(true, std::memory_order_release);
                    if (task.player->eventThread.joinable()) {
                        task.player->eventThread.join();
                    }
                    // Release TSFN off the JS main thread AFTER eventThread has exited so
                    // napi_release_threadsafe_function can never execute re-entrantly inside TsfnCallJs.
                    if (task.tsfn) {
                        napi_release_threadsafe_function(task.tsfn, napi_tsfn_release);
                        task.tsfn = nullptr;
                    }
                    if (task.player->handle) {
                        mpv.terminate(task.player->handle);
                        task.player->handle = nullptr;
                    }
                } else {
                    if (task.tsfn) {
                        napi_release_threadsafe_function(task.tsfn, napi_tsfn_release);
                        task.tsfn = nullptr;
                    }
                    if (task.rawHandle) {
                        mpv.terminate(task.rawHandle);
                    }
                }
                if (task.done) {
                    task.done->set_value();
                }
                if (!task.surface.empty()) {
                    std::lock_guard<std::mutex> lock(mutex);
                    const auto it = bySurface.find(task.surface);
                    if (it != bySurface.end()) {
                        auto& list = it->second;
                        list.erase(std::remove_if(list.begin(), list.end(),
                            [seq = task.seq](const std::pair<uint64_t, std::shared_future<void>>& item) {
                                return item.first == seq;
                            }), list.end());
                        if (list.empty()) {
                            bySurface.erase(it);
                        }
                    }
                }
            }
        }).detach();
    }
};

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

napi_value CreateString(napi_env env, const std::string& value)
{
    napi_value result;
    napi_create_string_utf8(env, value.c_str(), value.size(), &result);
    return result;
}

std::string String(napi_env env, napi_value value)
{
    size_t length = 0;
    if (napi_get_value_string_utf8(env, value, nullptr, 0, &length) != napi_ok || length > 32768) {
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

void WaitForSurfaceRetirement(const std::string& surface)
{
    if (surface.empty()) {
        return;
    }
    auto& coord = RetireCoordinator::Instance();
    std::vector<std::shared_future<void>> pending;
    {
        std::lock_guard<std::mutex> lock(coord.mutex);
        const auto it = coord.bySurface.find(surface);
        if (it == coord.bySurface.end() || it->second.empty()) {
            return;
        }
        pending.reserve(it->second.size());
        for (const auto& entry : it->second) {
            if (entry.second.valid()) {
                pending.push_back(entry.second);
            }
        }
    }
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(1200);
    for (const auto& future : pending) {
        if (!future.valid()) {
            continue;
        }
        const auto status = future.wait_until(deadline);
        if (status == std::future_status::timeout) {
            OH_LOG_Print(LOG_APP, LOG_WARN, kLogDomain, kLogTag,
                "Timed out waiting for retiring player on surface %{public}s", surface.c_str());
            break;
        }
    }
}

napi_threadsafe_function DetachPlayerTsfn(Player& player)
{
    std::lock_guard<std::mutex> lock(player.tsfnMutex);
    napi_threadsafe_function tsfn = player.notifyTsfn;
    player.notifyTsfn = nullptr;
    return tsfn;
}

void EnqueueRetireTask(RetireTask&& task)
{
    auto done = std::make_shared<std::promise<void>>();
    std::shared_future<void> future = done->get_future().share();
    auto& coord = RetireCoordinator::Instance();
    {
        std::lock_guard<std::mutex> lock(coord.mutex);
        coord.EnsureStartedLocked();
        const uint64_t seq = ++coord.nextSeq;
        if (!task.surface.empty()) {
            coord.bySurface[task.surface].emplace_back(seq, future);
        }
        task.seq = seq;
        task.done = std::move(done);
        coord.queue.push_back(std::move(task));
    }
    coord.cv.notify_one();
}

void RetireRaw(mpv_handle* handle, const std::string& surface, bool initialized = true)
{
    if (!handle) {
        return;
    }
    if (initialized) {
        int flag = 1;
        double zero = 0.0;
        const char* nullAo = "null";
        const char* noVid = "no";
        mpv.property(handle, 0, "pause", MPV_FORMAT_FLAG, &flag);
        mpv.property(handle, 0, "mute", MPV_FORMAT_FLAG, &flag);
        mpv.property(handle, 0, "volume", MPV_FORMAT_DOUBLE, &zero);
        mpv.property(handle, 0, "ao", MPV_FORMAT_STRING, &nullAo);
        mpv.property(handle, 0, "vid", MPV_FORMAT_STRING, &noVid);
        const char* stopCmd[] = {"stop", nullptr};
        mpv.command(handle, 0, stopCmd);
    }
    RetireTask task {};
    task.rawHandle = handle;
    task.surface = surface;
    EnqueueRetireTask(std::move(task));
}

void RetirePlayer(std::shared_ptr<Player> player)
{
    if (!player) {
        return;
    }
    player->stopping.store(true, std::memory_order_release);
    napi_threadsafe_function tsfn = DetachPlayerTsfn(*player);
    if (player->handle) {
        int flag = 1;
        double zero = 0.0;
        const char* nullAo = "null";
        const char* noVid = "no";
        mpv.property(player->handle, 0, "pause", MPV_FORMAT_FLAG, &flag);
        mpv.property(player->handle, 0, "mute", MPV_FORMAT_FLAG, &flag);
        mpv.property(player->handle, 0, "volume", MPV_FORMAT_DOUBLE, &zero);
        mpv.property(player->handle, 0, "ao", MPV_FORMAT_STRING, &nullAo);
        mpv.property(player->handle, 0, "vid", MPV_FORMAT_STRING, &noVid);
        const char* stopCmd[] = {"stop", nullptr};
        mpv.command(player->handle, 0, stopCmd);
        if (mpv.wakeup) {
            mpv.wakeup(player->handle);
        }
    }
    RetireTask task {};
    task.surface = player->surface;
    task.tsfn = tsfn;
    task.player = std::move(player);
    EnqueueRetireTask(std::move(task));
}

bool IsNativeStreamUrl(const std::string& url)
{
    return url.rfind("ytlocal://", 0) == 0 && url.size() > 10;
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

bool IsPrivateShortsCache(const std::string& path)
{
    constexpr char folder[] = "/cache/shorts_preload/";
    const auto offset = path.rfind(folder);
    if (path.rfind("/data/storage/", 0) != 0 || offset == std::string::npos ||
        path.find("/../") != std::string::npos) {
        return false;
    }
    const auto name = path.substr(offset + sizeof(folder) - 1);
    return name.size() == 17 &&
        (name.compare(11, 6, ".v.bin") == 0 || name.compare(11, 6, ".a.bin") == 0) &&
        name.substr(0, 11).find_first_not_of(
            "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-") == std::string::npos;
}

bool IsPrivateCachePath(const std::string& path)
{
    return path.rfind("/data/storage/", 0) == 0 && path.find("/../") == std::string::npos;
}

bool IsDirectGoogleVideoUrl(const std::string& url)
{
    return qtube_stream::IsAllowedGoogleVideoHttps(url);
}

bool HasYouTubeClientTag(const std::string& url, const char* clientName)
{
    const std::string name(clientName);
    const std::string qRaw = "c=" + name;
    const std::string qEnc = "c%3D" + name;
    const std::string pRaw = "/c/" + name + "/";
    const std::string pEnc = "%2Fc%2F" + name + "%2F";
    const std::string pEncLower = "%2fc%2f" + name + "%2f";
    auto containsDelimited = [&](const std::string& needle) -> bool {
        size_t pos = url.find(needle);
        while (pos != std::string::npos) {
            if (needle[0] != 'c') {
                return true;
            }
            const bool leftOk = pos == 0 || url[pos - 1] == '?' || url[pos - 1] == '&' || url[pos - 1] == '/';
            const size_t end = pos + needle.size();
            const bool rightOk = end == url.size() || url[end] == '&' || url[end] == '/' || url[end] == '#' || url[end] == '%';
            if (leftOk && rightOk) {
                return true;
            }
            pos = url.find(needle, pos + 1);
        }
        return false;
    };
    return containsDelimited(qRaw) || containsDelimited(qEnc) ||
        containsDelimited(pRaw) || containsDelimited(pEnc) || containsDelimited(pEncLower);
}

const char* DirectGoogleVideoUserAgent(const std::string& url)
{
    if (HasYouTubeClientTag(url, "VISIONOS")) {
        return "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15";
    }
    if (HasYouTubeClientTag(url, "IOS")) {
        return "com.google.ios.youtube/21.26.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)";
    }
    if (HasYouTubeClientTag(url, "ANDROID_VR")) {
        return "com.google.android.apps.youtube.vr.oculus/1.60.19 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip";
    }
    if (HasYouTubeClientTag(url, "TVHTML5")) {
        return "Mozilla/5.0 (ChromiumStylePlatform) Cobalt/Version";
    }
    return "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/136.0.0.0 Safari/537.36";
}

const char* HwDecCodecsWhitelist()
{
    static const std::string list = [] {
        // Restrict ohcodec-copy to H.264/HEVC; VP8/VP9/AV1 hardware copy can trigger stride/mosaic corruption
        // on newer Kirin/OpenHarmony builds while multi-threaded software decode / libdav1d stays clean.
        const std::pair<const char*, const char*> codecs[] = {
            {OH_AVCODEC_MIMETYPE_VIDEO_AVC, "h264"},
            {OH_AVCODEC_MIMETYPE_VIDEO_HEVC, "hevc"}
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

void ApplySwDecodeFallbackLocked(Player& player, const char* reason)
{
    if (!player.handle) {
        return;
    }
    player.hwdecFallbackTriggered = true;
    player.swFramedropApplied = true;
    const char* noHwdec = "no";
    const char* swFramedrop = "decoder+vo";
    mpv.property(player.handle, 0, "hwdec", MPV_FORMAT_STRING, &noHwdec);
    mpv.property(player.handle, 0, "framedrop", MPV_FORMAT_STRING, &swFramedrop);
    OH_LOG_Print(LOG_APP, LOG_WARN, kLogDomain, kLogTag,
        "Switching from ohcodec-copy to software decode (%{public}s)", reason ? reason : "fallback");
}

void MaybeSyncDecodePipelineLocked(Player& player, const char* triggerReason)
{
    if (!player.handle) {
        return;
    }
    const bool usingOhcodec = player.hwdecCurrent.rfind("ohcodec", 0) == 0;
    // Ensure software-decoded streams (VP9/AV1/etc., skipped by h264,hevc hwdec whitelist)
    // always allow decoder+vo framedrop instead of remaining stuck at framedrop=vo.
    if (player.hwdecCurrent == "no" && !player.swFramedropApplied) {
        player.swFramedropApplied = true;
        const char* swFramedrop = "decoder+vo";
        mpv.property(player.handle, 0, "framedrop", MPV_FORMAT_STRING, &swFramedrop);
    } else if (usingOhcodec && player.swFramedropApplied && !player.hwdecFallbackTriggered) {
        player.swFramedropApplied = false;
        const char* hwFramedrop = "vo";
        mpv.property(player.handle, 0, "framedrop", MPV_FORMAT_STRING, &hwFramedrop);
    }
    if (!player.hardwareDecodeRequested) {
        return;
    }
    const bool is4k = player.width >= 2000 || player.height >= 2000 || player.displayHeight >= 2000;
    if (player.hdrSource && !player.hwdecFallbackTriggered && (usingOhcodec || player.hardwareDecodeRequested)) {
        ApplySwDecodeFallbackLocked(player, triggerReason ? triggerReason : "hdr-source");
        return;
    }
    if (is4k && !player.hwdecFallbackTriggered && usingOhcodec) {
        ApplySwDecodeFallbackLocked(player, triggerReason ? triggerReason : "4k-copy-bottleneck");
    }
}

void MaybeAdaptOnFrameDropsLocked(Player& player)
{
    if (!player.handle || !player.started || player.paused || player.seeking || player.position < 0.8) {
        return;
    }
    const int64_t totalDrops = player.droppedFrames + player.decoderDroppedFrames;
    if (player.dropSampleStartPos < 0.0 || player.position < player.dropSampleStartPos) {
        player.dropSampleStartPos = player.position;
        player.dropSampleBaseline = totalDrops;
        return;
    }
    const double elapsed = player.position - player.dropSampleStartPos;
    if (elapsed < 2.2) {
        return;
    }
    const int64_t deltaDrops = std::max<int64_t>(0, totalDrops - player.dropSampleBaseline);
    player.dropSampleStartPos = player.position;
    player.dropSampleBaseline = totalDrops;
    // Ignore long/seek-discontinuous windows; require sustained >= 5 drops/sec over the sample window.
    if (elapsed > 8.0) {
        return;
    }

    const bool usingOhcodec = player.hwdecCurrent.rfind("ohcodec", 0) == 0;
    const double dropsPerSec = static_cast<double>(deltaDrops) / elapsed;
    if (player.hardwareDecodeRequested && !player.hwdecFallbackTriggered && usingOhcodec &&
        deltaDrops >= 14 && dropsPerSec >= 5.0) {
        ApplySwDecodeFallbackLocked(player, "high-hwdec-frame-drops");
    }
}

void MaybeSync4kSwFpsCapLocked(Player& player)
{
    if (!player.handle) {
        return;
    }
    if (player.height >= 2160 && player.hwdecCurrent == "no" && !player.sw4kFpsCapped) {
        player.sw4kFpsCapped = true;
        const char* vf30 = "lavfi=[fps=30]";
        const char* skipNonkey = "nonkey";
        mpv.property(player.handle, 0, "vf", MPV_FORMAT_STRING, &vf30);
        mpv.property(player.handle, 0, "vd-lavc-skiploopfilter", MPV_FORMAT_STRING, &skipNonkey);
        OH_LOG_Print(LOG_APP, LOG_INFO, kLogDomain, kLogTag,
            "4K software decode auto-capped to 30 fps (height=%{public}lld)",
            static_cast<long long>(player.height));
    } else if (player.sw4kFpsCapped && !player.hwdecCurrent.empty() && player.hwdecCurrent != "no") {
        player.sw4kFpsCapped = false;
        const char* emptyVf = "";
        mpv.property(player.handle, 0, "vf", MPV_FORMAT_STRING, &emptyVf);
        OH_LOG_Print(LOG_APP, LOG_INFO, kLogDomain, kLogTag,
            "Cleared 4K software fps cap after hardware decoder active (%{public}s)",
            player.hwdecCurrent.c_str());
    }
}

bool ReadPropertyLocked(Player& player, const mpv_event_property* property, uint64_t id)
{
    if (!property || !property->data) {
        return false;
    }
    if (id == 1 && property->format == MPV_FORMAT_DOUBLE) {
        const double pos = std::max(0.0, *static_cast<double*>(property->data));
        if (!player.seeking || player.seekReplyReceived) {
            player.lastTimePos = pos;
        }
        if (!player.seeking) {
            player.position = pos;
        }
        return false;
    } else if (id == 2 && property->format == MPV_FORMAT_FLAG) {
        const bool next = *static_cast<int*>(property->data) != 0;
        const bool changed = next != player.paused;
        player.paused = next;
        return changed;
    } else if (id == 3 && property->format == MPV_FORMAT_FLAG) {
        const bool next = *static_cast<int*>(property->data) != 0;
        const bool changed = next != player.buffering;
        player.buffering = next;
        return changed;
    } else if (id == 4 && property->format == MPV_FORMAT_INT64) {
        player.droppedFrames = *static_cast<int64_t*>(property->data);
        MaybeAdaptOnFrameDropsLocked(player);
    } else if (id == 5 && property->format == MPV_FORMAT_STRING) {
        const auto* mode = *static_cast<char**>(property->data);
        player.hwdecCurrent = mode ? mode : "";
        OH_LOG_Print(LOG_APP, LOG_INFO, kLogDomain, kLogTag, "Decoder %{public}s", mode ? mode : "unknown");
        MaybeSyncDecodePipelineLocked(player, "hwdec");
        MaybeSync4kSwFpsCapLocked(player);
    } else if (id == 6 && property->format == MPV_FORMAT_INT64) {
        const int64_t next = *static_cast<int64_t*>(property->data);
        const bool changed = next != player.height;
        player.height = next;
        OH_LOG_Print(LOG_APP, LOG_INFO, kLogDomain, kLogTag, "Video height %{public}lld px",
            static_cast<long long>(player.height));
        MaybeSyncDecodePipelineLocked(player, "height");
        MaybeSync4kSwFpsCapLocked(player);
        return changed;
    } else if (id == 7 && property->format == MPV_FORMAT_INT64) {
        const int64_t next = *static_cast<int64_t*>(property->data);
        const bool changed = next != player.width;
        player.width = next;
        MaybeSyncDecodePipelineLocked(player, "width");
        return changed;
    } else if (id == 8 && property->format == MPV_FORMAT_INT64) {
        const int64_t next = *static_cast<int64_t*>(property->data);
        const bool changed = next != player.displayHeight;
        player.displayHeight = next;
        MaybeSyncDecodePipelineLocked(player, "dheight");
        return changed;
    } else if (id == 11 && property->format == MPV_FORMAT_INT64) {
        player.decoderDroppedFrames = *static_cast<int64_t*>(property->data);
        MaybeAdaptOnFrameDropsLocked(player);
    } else if (id == 12 && property->format == MPV_FORMAT_INT64) {
        OH_LOG_Print(LOG_APP, LOG_INFO, kLogDomain, kLogTag, "Audio output %{public}lld Hz",
            static_cast<long long>(*static_cast<int64_t*>(property->data)));
    } else if (id == 13 && property->format == MPV_FORMAT_DOUBLE) {
        OH_LOG_Print(LOG_APP, LOG_INFO, kLogDomain, kLogTag, "Audio volume %{public}.0f",
            *static_cast<double*>(property->data));
    } else if (id == 14 && property->format == MPV_FORMAT_FLAG) {
        OH_LOG_Print(LOG_APP, LOG_INFO, kLogDomain, kLogTag, "Audio mute %{public}d", *static_cast<int*>(property->data));
    } else if (id == 15 && property->format == MPV_FORMAT_DOUBLE) {
        const double sync = *static_cast<double*>(property->data);
        if (std::isfinite(sync)) {
            player.avsync = sync;
        }
    } else if ((id == 9 || id == 10) && property->format == MPV_FORMAT_STRING) {
        const char* transfer = *static_cast<char**>(property->data);
        const std::string t = transfer ? std::string(transfer) : std::string();
        if (id == 9) {
            player.srcGamma = t;
            player.hdrSource = (t == "pq" || t == "hlg" || t == "dolbyvision");
            if (player.hdrSource) {
                MaybeSyncDecodePipelineLocked(player, "hdr-gamma");
            }
        } else if (id == 10) {
            player.hdrOutput = (t == "pq" || t == "hlg");
        }
        if (transfer) {
            OH_LOG_Print(LOG_APP, LOG_INFO, kLogDomain, kLogTag, "Video %{public}s transfer %{public}s",
                id == 9 ? "source" : "output", transfer);
        }
    }
    return false;
}

bool ProcessEventLocked(Player& player, const mpv_event* event)
{
    if (!event || event->event_id == MPV_EVENT_NONE) {
        return false;
    }
    if (event->event_id == MPV_EVENT_PROPERTY_CHANGE) {
        return ReadPropertyLocked(player, static_cast<mpv_event_property*>(event->data), event->reply_userdata);
    }
    if (event->event_id == MPV_EVENT_LOG_MESSAGE) {
        const auto* log = static_cast<mpv_event_log_message*>(event->data);
        if (log && log->prefix && log->text && std::string(log->text).find("://") == std::string::npos) {
            const std::string prefix(log->prefix);
            const std::string text(log->text);
            if (player.hardwareDecodeRequested && !player.hwdecFallbackTriggered &&
                (text.find("Stride change unsupported") != std::string::npos ||
                 text.find("OHCodec: unsupported") != std::string::npos ||
                 text.find("Failed to create ohcodec") != std::string::npos ||
                 text.find("Failed to init ohcodec") != std::string::npos ||
                 text.find("Failed to alloc ohcodec") != std::string::npos ||
                 text.find("Failed to configure ohcodec") != std::string::npos ||
                 text.find("ohcodec decode failed") != std::string::npos ||
                 text.find("Invalid width/height") != std::string::npos)) {
                player.hwdecFallbackTriggered = true;
                player.swFramedropApplied = true;
                const char* noHwdec = "no";
                const char* swFramedrop = "decoder+vo";
                mpv.property(player.handle, 0, "hwdec", MPV_FORMAT_STRING, &noHwdec);
                mpv.property(player.handle, 0, "framedrop", MPV_FORMAT_STRING, &swFramedrop);
                OH_LOG_Print(LOG_APP, LOG_WARN, kLogDomain, kLogTag,
                    "OHCodec issue detected; switching to software decode: %{public}s", log->text);
            }
            if (prefix == "vd") {
                OH_LOG_Print(LOG_APP, LOG_INFO, kLogDomain, kLogTag, "Decoder detail %{public}s", log->text);
            } else if (prefix == "ao" || prefix.rfind("ao/", 0) == 0 || prefix == "ad") {
                OH_LOG_Print(LOG_APP, LOG_WARN, kLogDomain, kLogTag, "Audio detail [%{public}s] %{public}s",
                    log->prefix, log->text);
            } else if (log->log_level <= MPV_LOG_LEVEL_WARN &&
                (prefix == "vo" || prefix.rfind("vo/", 0) == 0 || prefix == "ffmpeg" ||
                 prefix == "demux" || prefix == "hls" || prefix == "cplayer")) {
                OH_LOG_Print(LOG_APP, LOG_WARN, kLogDomain, kLogTag, "Engine detail [%{public}s] %{public}s",
                    log->prefix, log->text);
            }
        }
        return false;
    }
    if (event->event_id == MPV_EVENT_FILE_LOADED) {
        if (!player.pendingAudioUrl.empty()) {
            const auto audio = player.pendingAudioUrl;
            player.pendingAudioUrl.clear();
            const char* addAudio[] = {"audio-add", audio.c_str(), "select", nullptr};
            const int arc = mpv.command(player.handle, 0, addAudio);
            OH_LOG_Print(LOG_APP, arc < 0 ? LOG_WARN : LOG_INFO, kLogDomain, kLogTag,
                "Fallback audio-add on FILE_LOADED: %{public}s", arc < 0 ? mpv.error(arc) : "ok");
        }
        return false;
    }
    if (event->event_id == MPV_EVENT_START_FILE) {
        player.replacingMedia = false;
        player.completed = false;
        player.error = 0;
        return false;
    }
    if (event->event_id == MPV_EVENT_SEEK) {
        player.lastTimePos = -1;
        player.dropSampleStartPos = -1.0;
        return false;
    }
    if (event->event_id == MPV_EVENT_PLAYBACK_RESTART) {
        if (!player.replacingMedia) {
            const bool firstStart = !player.started;
            player.started = true;
            player.dropSampleStartPos = -1.0;
            if (firstStart && player.videoOutputEnabled && player.surfaceWidth > 0 && player.surfaceHeight > 0) {
                const auto size = std::to_string(player.surfaceWidth) + "x" + std::to_string(player.surfaceHeight);
                const char* value = size.c_str();
                mpv.property(player.handle, 2, "ohos-surface-size", MPV_FORMAT_STRING, &value);
            }
            if (player.seeking) {
                if (player.activeSeekId == 0 || player.seekReplyReceived) {
                    player.seeking = false;
                    player.activeSeekId = 0;
                    player.seekReplyReceived = false;
                    player.seekRestartSeen = false;
                    if (player.lastTimePos >= 0) {
                        player.position = player.lastTimePos;
                    }
                } else {
                    player.seekRestartSeen = true;
                }
            }
            player.completed = false;
            return true;
        }
        return false;
    }
    if (event->event_id == MPV_EVENT_END_FILE) {
        const auto* end = static_cast<mpv_event_end_file*>(event->data);
        const bool pendingUnrepliedSeek = player.seeking && !player.seekReplyReceived;
        player.seeking = false;
        player.activeSeekId = 0;
        player.seekReplyReceived = false;
        player.seekRestartSeen = false;
        if (player.replacingMedia) {
            player.completed = false;
            player.error = 0;
            return false;
        }
        if (end->reason == MPV_END_FILE_REASON_EOF && pendingUnrepliedSeek) {
            player.completed = false;
            player.position = player.preSeekPosition;
            player.error = MPV_ERROR_COMMAND;
        } else {
            player.completed = end->reason == MPV_END_FILE_REASON_EOF;
            if (end->reason == MPV_END_FILE_REASON_ERROR) {
                player.error = end->error < 0 ? end->error : -1;
            } else if (end->reason == MPV_END_FILE_REASON_STOP || end->reason == MPV_END_FILE_REASON_QUIT) {
                player.error = -2;
            } else {
                player.error = 0;
            }
        }
        return true;
    }
    if (event->event_id == MPV_EVENT_COMMAND_REPLY && event->reply_userdata == 1 && event->error < 0) {
        player.error = event->error;
        return true;
    }
    if (event->event_id == MPV_EVENT_COMMAND_REPLY && event->reply_userdata >= 100) {
        if (event->reply_userdata == player.activeSeekId) {
            if (event->error < 0) {
                player.seeking = false;
                player.activeSeekId = 0;
                player.seekReplyReceived = false;
                player.seekRestartSeen = false;
                player.position = player.preSeekPosition;
                return true;
            } else if (player.seekRestartSeen) {
                player.seeking = false;
                player.activeSeekId = 0;
                player.seekReplyReceived = false;
                player.seekRestartSeen = false;
                if (player.lastTimePos >= 0) {
                    player.position = player.lastTimePos;
                }
                return true;
            } else {
                player.seekReplyReceived = true;
                player.lastTimePos = -1;
            }
        }
    }
    return false;
}

void NotifyArkTsIfSubscribed(Player& player)
{
    if (player.stopping.load(std::memory_order_acquire)) {
        return;
    }
    if (player.notifyQueued.exchange(true, std::memory_order_acq_rel)) {
        return;
    }
    std::lock_guard<std::mutex> lock(player.tsfnMutex);
    if (!player.notifyTsfn) {
        player.notifyQueued.store(false, std::memory_order_release);
        return;
    }
    const napi_status rc = napi_call_threadsafe_function(player.notifyTsfn, nullptr, napi_tsfn_nonblocking);
    if (rc != napi_ok) {
        player.notifyQueued.store(false, std::memory_order_release);
    }
}

void SampleClockAndSync(const std::shared_ptr<Player>& player, bool includeAvsync)
{
    if (!mpv.getProperty || !player || !player->handle || player->stopping.load(std::memory_order_acquire)) {
        return;
    }
    double pos = -1.0;
    const bool hasPos = mpv.getProperty(player->handle, "time-pos", MPV_FORMAT_DOUBLE, &pos) >= 0 &&
        std::isfinite(pos) && pos >= 0.0;
    double sync = 0.0;
    const bool hasSync = includeAvsync &&
        mpv.getProperty(player->handle, "avsync", MPV_FORMAT_DOUBLE, &sync) >= 0 &&
        std::isfinite(sync);
    if (!hasPos && !hasSync) {
        return;
    }
    std::lock_guard<std::mutex> lock(player->stateMutex);
    if (hasPos) {
        if (!player->seeking || player->seekReplyReceived) {
            player->lastTimePos = pos;
        }
        if (!player->seeking) {
            player->position = pos;
        }
    }
    if (hasSync) {
        player->avsync = sync;
    }
}

void StartEventThread(const std::shared_ptr<Player>& player)
{
    player->eventThread = std::thread([player] {
        auto lastSampleAt = std::chrono::steady_clock::now() - std::chrono::seconds(10);
        while (!player->stopping.load(std::memory_order_acquire)) {
            double waitSec = 0.25;
            {
                std::lock_guard<std::mutex> lock(player->stateMutex);
                if (!player->started || player->seeking || player->replacingMedia) {
                    waitSec = 0.08;
                } else if (player->paused) {
                    waitSec = 5.0;
                } else if (!player->videoOutputEnabled) {
                    waitSec = 1.0;
                } else {
                    waitSec = 0.25;
                }
            }
            const mpv_event* event = mpv.wait(player->handle, waitSec);
            if (player->stopping.load(std::memory_order_acquire)) {
                break;
            }
            bool notify = false;
            bool forceClockSample = false;
            bool shouldSampleClock = false;
            bool sampleAvsync = false;
            {
                std::lock_guard<std::mutex> lock(player->stateMutex);
                auto handleEv = [&](const mpv_event* ev) {
                    if (!ev || ev->event_id == MPV_EVENT_NONE) {
                        return;
                    }
                    if (ev->event_id == MPV_EVENT_PLAYBACK_RESTART || ev->event_id == MPV_EVENT_SEEK ||
                        (ev->event_id == MPV_EVENT_COMMAND_REPLY && ev->reply_userdata >= 100)) {
                        forceClockSample = true;
                    }
                    if (ProcessEventLocked(*player, ev)) {
                        notify = true;
                    }
                };
                if (event && event->event_id != MPV_EVENT_NONE) {
                    handleEv(event);
                    if (event->event_id == MPV_EVENT_SHUTDOWN) {
                        break;
                    }
                    // Drain any immediately queued events without blocking so rapid bursts coalesce cleanly.
                    for (int burst = 0; burst < 64 && !player->stopping.load(std::memory_order_acquire); ++burst) {
                        const mpv_event* nextEv = mpv.wait(player->handle, 0);
                        if (!nextEv || nextEv->event_id == MPV_EVENT_NONE) {
                            break;
                        }
                        handleEv(nextEv);
                        if (nextEv->event_id == MPV_EVENT_SHUTDOWN) {
                            player->stopping.store(true, std::memory_order_release);
                            break;
                        }
                    }
                }
                if (player->seeking &&
                    std::chrono::steady_clock::now() - player->seekStartedAt >= std::chrono::milliseconds(3000)) {
                    player->seeking = false;
                    player->activeSeekId = 0;
                    player->seekReplyReceived = false;
                    player->seekRestartSeen = false;
                    if (player->lastTimePos >= 0) {
                        player->position = player->lastTimePos;
                    }
                    forceClockSample = true;
                    notify = true;
                }
                if (!player->replacingMedia && player->started && !player->completed) {
                    const auto now = std::chrono::steady_clock::now();
                    const auto minGap = player->videoOutputEnabled
                        ? std::chrono::milliseconds(200)
                        : std::chrono::milliseconds(900);
                    if (forceClockSample || (!player->paused && (now - lastSampleAt) >= minGap)) {
                        shouldSampleClock = true;
                        sampleAvsync = player->videoOutputEnabled && !player->paused;
                    }
                }
            }
            if (shouldSampleClock) {
                SampleClockAndSync(player, sampleAvsync);
                lastSampleAt = std::chrono::steady_clock::now();
            }
            if (notify) {
                NotifyArkTsIfSubscribed(*player);
            }
        }
    });
}

void TsfnCallJs(napi_env env, napi_value jsCb, void* context, void*)
{
    auto* weakPtr = static_cast<std::weak_ptr<Player>*>(context);
    std::shared_ptr<Player> player = weakPtr ? weakPtr->lock() : nullptr;
    if (!player || player->stopping.load(std::memory_order_acquire)) {
        return;
    }
    player->notifyQueued.store(false, std::memory_order_release);
    if (!env || !jsCb) {
        return;
    }
    napi_value undef = nullptr;
    napi_get_undefined(env, &undef);
    napi_value ignored = nullptr;
    napi_call_function(env, undef, jsCb, 0, nullptr, &ignored);
}

void TsfnFinalize(napi_env, void*, void* hint)
{
    delete static_cast<std::weak_ptr<Player>*>(hint);
}

napi_value Create(napi_env env, napi_callback_info info)
{
    size_t count = 13;
    napi_value args[13];
    napi_get_cb_info(env, info, &count, args, nullptr, nullptr);
    if (count < 7) {
        return Number(env, 0);
    }
    const auto url = String(env, args[0]);
    const auto surface = String(env, args[1]);
    const auto audioUrl = count >= 12 ? String(env, args[11]) : std::string();
    double audioDelay = 0;
    if (count >= 13 && napi_get_value_double(env, args[12], &audioDelay) == napi_ok && std::isfinite(audioDelay)) {
        audioDelay = std::clamp(audioDelay, -1.0, 1.0);
    } else {
        audioDelay = 0;
    }
    const bool liveHls = url.size() >= 10 && url.compare(url.size() - 10, 10, "/live.m3u8") == 0;
    const bool dvrHls = url.size() >= 9 && url.compare(url.size() - 9, 9, "/dvr.m3u8") == 0;
    const bool isBridgeUrl = (url.rfind("http://", 0) == 0 || url.rfind("https://", 0) == 0) &&
        (url.find("/api/v1/media/proxy?") != std::string::npos || url.find("/api/v1/stream/") != std::string::npos);
    const bool isLocalProxyUrl = url.rfind("http://127.0.0.1:", 0) == 0 &&
        url.find("/yt?k=") != std::string::npos;
    const bool isNativeStream = IsNativeStreamUrl(url);
    const bool isDirectYouTube = IsDirectGoogleVideoUrl(url);
    const bool isShortsCache = IsPrivateShortsCache(url);
    if ((url.rfind("http://127.0.0.1:", 0) != 0 && !isBridgeUrl && !isNativeStream && !isDirectYouTube &&
         !IsPrivateDownload(url) && !isShortsCache) || surface.empty() ||
        surface.find_first_not_of("0123456789") != std::string::npos) {
        return Number(env, 0);
    }
    if (!EnsureMpvLoaded()) {
        return Number(env, 0);
    }
    WaitForSurfaceRetirement(surface);

    const bool dash = url.size() >= 4 && url.compare(url.size() - 4, 4, ".mpd") == 0;
    const bool rollingHls = (url.size() >= 12 && url.compare(url.size() - 12, 12, "/stream.m3u8") == 0) ||
        (url.find("/resume-") != std::string::npos && url.size() >= 5 && url.compare(url.size() - 5, 5, ".m3u8") == 0);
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
    bool videoOutputEnabled = true;
    if (count >= 11) {
        napi_get_value_bool(env, args[10], &videoOutputEnabled);
    }
    auto* handle = mpv.create();
    if (!handle) {
        return Number(env, 0);
    }
    const std::pair<const char*, const char*> options[] = {
        {"wid", surface.c_str()}, {"vo", "gpu-next"}, {"gpu-api", "vulkan"}, {"gpu-context", "ohosvk"},
        // Follow the input transfer function so SDR clips keep their SDR surface.
        {"target-colorspace-hint", "yes"}, {"target-colorspace-hint-mode", "source"},
        {"ao", "ohaudio"}, {"audio-samplerate", "48000"}, {"hwdec", hardwareDecode ? "ohcodec-copy" : "no"}, {"vd-lavc-software-fallback", "yes"},
        {"vd-lavc-threads", "0"},
        {"hwdec-codecs", hardwareDecode ? HwDecCodecsWhitelist() : "no"},
        {"video-sync", "audio"}, {"framedrop", hardwareDecode ? "vo" : "decoder+vo"},
        // Lightweight libplacebo pipeline and persistent shader cache (preserve native FBO/swapchain for HDR & resize integrity).
        {"scale", "bilinear"}, {"cscale", "bilinear"}, {"dscale", "bilinear"},
        {"dither", "no"}, {"deband", "no"},
        {"correct-downscaling", "no"}, {"linear-downscaling", "no"}, {"sigmoid-upscaling", "no"},
        {"hdr-compute-peak", "no"}, {"gpu-shader-cache", "yes"},
        {"audio-buffer", "0.2"}, {"demuxer-readahead-secs", dash ? "8" : "12"}, {"network-timeout", dash ? "25" : "12"},
        {"cache", dash ? "yes" : "auto"},
        {"hr-seek", "yes"}, {"hr-seek-demuxer-offset", dash ? "1" : "7"},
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
    mpv.option(handle, "vd-lavc-skiploopfilter", outputFrameRateLimit > 0 ? "nonkey" : "nonref");
    if (std::abs(audioDelay) >= 0.0005) {
        const auto delayStr = std::to_string(audioDelay);
        mpv.option(handle, "audio-delay", delayStr.c_str());
    }
    if (rollingHls || liveHls || dvrHls) {
        mpv.option(handle, "demuxer-lavf-o", liveHls ? "live_start_index=-3" : "live_start_index=0");
    }
    if (!shaderCacheDir.empty() && IsPrivateCachePath(shaderCacheDir)) {
        mpv.option(handle, "gpu-shader-cache-dir", shaderCacheDir.c_str());
    }
    if (dash) {
        for (const auto& [name, value] : std::initializer_list<std::pair<const char*, const char*>>{
            {"cache-secs", "10"}, {"demuxer-max-bytes", "20MiB"}, {"demuxer-max-back-bytes", "4MiB"},
            {"demuxer-lavf-analyzeduration", "1.0"}, {"demuxer-lavf-probesize", "1048576"}
        }) {
            const int result = mpv.option(handle, name, value);
            if (result < 0) {
                OH_LOG_Print(LOG_APP, LOG_WARN, kLogDomain, kLogTag, "MPV option %{public}s: %{public}s",
                    name, mpv.error(result));
            }
        }
    } else if (isNativeStream) {
        mpv.option(handle, "cache", "yes");
        mpv.option(handle, "cache-pause-initial", "no");
        mpv.option(handle, "cache-secs", "14");
        mpv.option(handle, "demuxer-readahead-secs", "10");
        mpv.option(handle, "demuxer-max-bytes", "16MiB");
        mpv.option(handle, "demuxer-max-back-bytes", "4MiB");
        mpv.option(handle, "demuxer-lavf-probesize", "262144");
        mpv.option(handle, "demuxer-lavf-analyzeduration", "0.5");
        mpv.option(handle, "hr-seek-demuxer-offset", "0.5");
    } else if (isBridgeUrl || isLocalProxyUrl || isDirectYouTube) {
        const bool isVodMasterHls = url.find("/master.m3u8") != std::string::npos;
        const bool isProxyHls = isVodMasterHls ||
            url.find("&hls=1") != std::string::npos ||
            url.find("hls_variant") != std::string::npos ||
            url.find("hls_playlist") != std::string::npos ||
            url.find("yt_live_broadcast") != std::string::npos ||
            url.find(".m3u8") != std::string::npos;
        const bool isProxyLiveHls = isProxyHls && !isVodMasterHls;
        mpv.option(handle, "cache", "yes");
        mpv.option(handle, "cache-pause-initial", "no");
        mpv.option(handle, "cache-secs", "14");
        mpv.option(handle, "demuxer-readahead-secs", "10");
        mpv.option(handle, "demuxer-max-bytes", "16MiB");
        mpv.option(handle, "demuxer-max-back-bytes", "4MiB");
        mpv.option(handle, "demuxer-lavf-probesize", isProxyHls ? "1048576" : "262144");
        mpv.option(handle, "demuxer-lavf-analyzeduration", isProxyHls ? "1.5" : "0.5");
        if (isProxyLiveHls) {
            mpv.option(handle, "stream-lavf-o",
                "reconnect=1,reconnect_streamed=1,reconnect_on_network_error=1,reconnect_on_http_error=5xx,reconnect_delay_max=2");
            mpv.option(handle, "demuxer-lavf-o",
                "live_start_index=-3,allowed_extensions=ALL,allowed_segment_extensions=ALL,extension_picky=0");
        } else if (isVodMasterHls) {
            mpv.option(handle, "stream-lavf-o",
                "reconnect=1,reconnect_streamed=1,reconnect_on_network_error=1,reconnect_on_http_error=5xx,reconnect_delay_max=2");
            mpv.option(handle, "demuxer-lavf-o",
                "allowed_extensions=ALL,allowed_segment_extensions=ALL,extension_picky=0");
        } else {
            mpv.option(handle, "stream-lavf-o",
                "reconnect=1,reconnect_streamed=1,reconnect_on_network_error=1,reconnect_on_http_error=5xx,reconnect_delay_max=2");
        }
        mpv.option(handle, "hr-seek-demuxer-offset", "0.5");
        mpv.option(handle, "network-timeout", "8");
        if (isDirectYouTube) {
            mpv.option(handle, "user-agent", DirectGoogleVideoUserAgent(url));
        }
    } else if (isShortsCache) {
        mpv.option(handle, "demuxer-lavf-probesize", "262144");
        mpv.option(handle, "demuxer-lavf-analyzeduration", "0.3");
        mpv.option(handle, "demuxer-max-bytes", "4MiB");
        mpv.option(handle, "demuxer-max-back-bytes", "2MiB");
        mpv.option(handle, "hr-seek-demuxer-offset", "0.5");
        if (IsDirectGoogleVideoUrl(audioUrl)) {
            mpv.option(handle, "user-agent", DirectGoogleVideoUserAgent(audioUrl));
            mpv.option(handle, "stream-lavf-o",
                "reconnect=1,reconnect_streamed=1,reconnect_on_network_error=1,reconnect_on_http_error=5xx,reconnect_delay_max=2");
            mpv.option(handle, "network-timeout", "8");
        }
    } else {
        mpv.option(handle, "demuxer-max-bytes", "4MiB");
        mpv.option(handle, "demuxer-max-back-bytes", "2MiB");
    }
    if (access("/etc/ssl/certs/cacert.pem", R_OK) == 0) {
        mpv.option(handle, "tls-ca-file", "/etc/ssl/certs/cacert.pem");
        mpv.option(handle, "tls-verify", "yes");
    }
    if (!videoOutputEnabled) {
        mpv.option(handle, "vid", "no");
    }
    if (outputFrameRateLimit == 30) {
        const int result = mpv.option(handle, "vf", "lavfi=[fps=30]");
        OH_LOG_Print(LOG_APP, result < 0 ? LOG_WARN : LOG_INFO, kLogDomain, kLogTag,
            "4K software output frame rate limit: %{public}s", result < 0 ? mpv.error(result) : "30 fps");
    }
    if (rollingHls || liveHls || dvrHls) {
        mpv.option(handle, "demuxer-lavf-analyzeduration", (liveHls || dvrHls) ? "1.2" : "0.8");
    }
    if (rollingHls) {
        mpv.option(handle, "demuxer-lavf-probesize", "1048576");
        mpv.option(handle, "hr-seek-demuxer-offset", "0.5");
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
    const bool audioUrlAllowed = !audioUrl.empty() &&
        (audioUrl.rfind("http://", 0) == 0 || audioUrl.rfind("https://", 0) == 0 ||
         IsNativeStreamUrl(audioUrl) || IsPrivateShortsCache(audioUrl) || IsPrivateDownload(audioUrl));
    bool audioOptionAttached = false;
    if (audioUrlAllowed) {
        mpv_node elem {};
        elem.format = MPV_FORMAT_STRING;
        elem.u.string = const_cast<char*>(audioUrl.c_str());
        mpv_node_list list {};
        list.num = 1;
        list.values = &elem;
        mpv_node root {};
        root.format = MPV_FORMAT_NODE_ARRAY;
        root.u.list = &list;
        const int arc = mpv.optionNode(handle, "audio-files", MPV_FORMAT_NODE, &root);
        audioOptionAttached = arc >= 0;
        OH_LOG_Print(LOG_APP, arc < 0 ? LOG_WARN : LOG_INFO, kLogDomain, kLogTag,
            "Init audio-files node array: %{public}s", arc < 0 ? mpv.error(arc) : "ok");
    }
    const int status = mpv.initialize(handle);
    if (status < 0) {
        OH_LOG_Print(LOG_APP, LOG_ERROR, kLogDomain, kLogTag, "MPV initialize: %{public}s", mpv.error(status));
        RetireRaw(handle, surface, false);
        return Number(env, 0);
    }
    // Attach zero-copy C++ ytlocal:// stream_cb protocol right after mpv_initialize and before loadfile.
    if (mpv.streamCbAddRo) {
        qtube_stream::AttachProtocol(handle, mpv.streamCbAddRo);
    }
    mpv.requestLogs(handle, "warn");
    // Only observe low-frequency state properties; time-pos/avsync are sampled on bounded cadence in StartEventThread
    // so background audio-only playback wakes at 1 Hz instead of ~60 Hz.
    if (!mpv.getProperty) {
        mpv.observe(handle, 1, "time-pos", MPV_FORMAT_DOUBLE);
        mpv.observe(handle, 15, "avsync", MPV_FORMAT_DOUBLE);
    }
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
        RetireRaw(handle, surface, true);
        return Number(env, 0);
    }
    const int32_t id = ++nextPlayer;
    auto player = std::make_shared<Player>();
    player->handle = handle;
    player->surface = surface;
    player->surfaceWidth = width > 0 ? width : 0;
    player->surfaceHeight = height > 0 ? height : 0;
    player->position = std::max(0.0, offset);
    player->paused = !playing;
    player->videoOutputEnabled = videoOutputEnabled;
    player->audioDelay = audioDelay;
    player->hardwareDecodeRequested = hardwareDecode;
    player->hwdecFallbackTriggered = false;
    player->swFramedropApplied = !hardwareDecode;
    player->sw4kFpsCapped = (outputFrameRateLimit == 30);
    if (!audioOptionAttached && audioUrlAllowed) {
        player->pendingAudioUrl = audioUrl;
    }
    players.emplace(id, player);
    StartEventThread(player);
    return Number(env, id);
}

napi_value SetEventCallback(napi_env env, napi_callback_info info)
{
    size_t count = 2;
    napi_value args[2];
    napi_get_cb_info(env, info, &count, args, nullptr, nullptr);
    const auto it = players.find(count >= 2 ? Int(env, args[0]) : 0);
    if (it == players.end()) {
        return Boolean(env, false);
    }
    napi_valuetype cbType = napi_undefined;
    if (napi_typeof(env, args[1], &cbType) != napi_ok || cbType != napi_function) {
        return Boolean(env, false);
    }
    auto player = it->second;
    napi_threadsafe_function prevTsfn = DetachPlayerTsfn(*player);
    if (prevTsfn) {
        RetireTask retireOld {};
        retireOld.tsfn = prevTsfn;
        EnqueueRetireTask(std::move(retireOld));
    }
    napi_value workName = CreateString(env, "QtubeMpvEvent");
    auto* weakHint = new std::weak_ptr<Player>(player);
    napi_threadsafe_function tsfn = nullptr;
    const napi_status rc = napi_create_threadsafe_function(
        env, args[1], nullptr, workName, 4, 1, weakHint, TsfnFinalize, weakHint, TsfnCallJs, &tsfn);
    if (rc != napi_ok || !tsfn) {
        delete weakHint;
        return Boolean(env, false);
    }
    {
        std::lock_guard<std::mutex> lock(player->tsfnMutex);
        player->notifyTsfn = tsfn;
    }
    return Boolean(env, true);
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
    auto& player = *it->second;
    double position = 0;
    bool started = false;
    bool paused = false;
    bool buffering = false;
    bool seeking = false;
    bool completed = false;
    int64_t droppedFrames = 0;
    int64_t decoderDroppedFrames = 0;
    double avsync = 0;
    int64_t height = 0;
    int64_t width = 0;
    int64_t displayHeight = 0;
    bool hdrOutput = false;
    int error = 0;
    {
        // O(1) non-blocking snapshot read updated continuously by the dedicated C++ event thread.
        std::lock_guard<std::mutex> lock(player.stateMutex);
        position = player.position;
        started = player.started;
        paused = player.paused;
        buffering = player.buffering;
        seeking = player.seeking;
        completed = player.completed;
        droppedFrames = player.droppedFrames;
        decoderDroppedFrames = player.decoderDroppedFrames;
        avsync = player.avsync;
        height = player.height;
        width = player.width;
        displayHeight = player.displayHeight;
        hdrOutput = player.hdrOutput;
        error = player.error;
    }
    napi_set_named_property(env, result, "position", Number(env, position));
    napi_set_named_property(env, result, "started", Boolean(env, started));
    napi_set_named_property(env, result, "paused", Boolean(env, paused));
    napi_set_named_property(env, result, "buffering", Boolean(env, buffering));
    napi_set_named_property(env, result, "seeking", Boolean(env, seeking));
    napi_set_named_property(env, result, "completed", Boolean(env, completed));
    napi_set_named_property(env, result, "droppedFrames", Number(env, droppedFrames));
    napi_set_named_property(env, result, "decoderDroppedFrames", Number(env, decoderDroppedFrames));
    napi_set_named_property(env, result, "avsync", Number(env, avsync));
    napi_set_named_property(env, result, "height", Number(env, height));
    napi_set_named_property(env, result, "displayHeight", Number(env, displayHeight));
    napi_set_named_property(env, result, "hdrOutput", Boolean(env, hdrOutput));
    const double aspect = displayHeight > 0 ? static_cast<double>(width) / displayHeight : 0;
    napi_set_named_property(env, result, "aspect", Number(env, aspect));
    napi_set_named_property(env, result, "error", Number(env, error));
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
    const bool ok = mpv.property(it->second->handle, 0, "pause", MPV_FORMAT_FLAG, &pause) >= 0;
    if (ok && mpv.wakeup) {
        mpv.wakeup(it->second->handle);
    }
    return Boolean(env, ok);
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
    return Boolean(env, mpv.property(it->second->handle, 0, "volume", MPV_FORMAT_DOUBLE, &volume) >= 0);
}

napi_value SetSpeed(napi_env env, napi_callback_info info)
{
    size_t count = 2;
    napi_value args[2];
    napi_get_cb_info(env, info, &count, args, nullptr, nullptr);
    const auto it = players.find(count == 2 ? Int(env, args[0]) : 0);
    double speed = 0;
    if (it == players.end() || napi_get_value_double(env, args[1], &speed) != napi_ok ||
        !std::isfinite(speed) || speed < 0.25 || speed > 3.0) {
        return Boolean(env, false);
    }
    return Boolean(env, mpv.property(it->second->handle, 0, "speed", MPV_FORMAT_DOUBLE, &speed) >= 0);
}

napi_value SetAudioDelay(napi_env env, napi_callback_info info)
{
    size_t count = 2;
    napi_value args[2];
    napi_get_cb_info(env, info, &count, args, nullptr, nullptr);
    const auto it = players.find(count == 2 ? Int(env, args[0]) : 0);
    double seconds = 0;
    if (it == players.end() || napi_get_value_double(env, args[1], &seconds) != napi_ok ||
        !std::isfinite(seconds)) {
        return Boolean(env, false);
    }
    seconds = std::clamp(seconds, -1.0, 1.0);
    const int status = mpv.property(it->second->handle, 0, "audio-delay", MPV_FORMAT_DOUBLE, &seconds);
    if (status >= 0) {
        std::lock_guard<std::mutex> lock(it->second->stateMutex);
        it->second->audioDelay = seconds;
        OH_LOG_Print(LOG_APP, LOG_INFO, kLogDomain, kLogTag, "Audio delay %{public}.0f ms", seconds * 1000.0);
    }
    return Boolean(env, status >= 0);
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
    {
        std::lock_guard<std::mutex> lock(it->second->stateMutex);
        it->second->surfaceWidth = width;
        it->second->surfaceHeight = height;
    }
    const auto size = std::to_string(width) + "x" + std::to_string(height);
    const char* value = size.c_str();
    const int status = mpv.property(it->second->handle, 2, "ohos-surface-size", MPV_FORMAT_STRING, &value);
    if (status >= 0) {
        OH_LOG_Print(LOG_APP, LOG_INFO, kLogDomain, kLogTag, "Surface layout %{public}s", value);
    }
    return Boolean(env, status >= 0);
}

napi_value SwapSurface(napi_env env, napi_callback_info info)
{
    size_t count = 4;
    napi_value args[4];
    napi_get_cb_info(env, info, &count, args, nullptr, nullptr);
    const auto it = players.find(count >= 2 ? Int(env, args[0]) : 0);
    if (it == players.end()) {
        return Boolean(env, false);
    }
    const auto nextSurface = String(env, args[1]);
    if (nextSurface.empty() || nextSurface.find_first_not_of("0123456789") != std::string::npos) {
        return Boolean(env, false);
    }
    WaitForSurfaceRetirement(nextSurface);
    const char* widVal = nextSurface.c_str();
    const int rc = mpv.property(it->second->handle, 0, "wid", MPV_FORMAT_STRING, &widVal);
    if (rc < 0) {
        return Boolean(env, false);
    }
    it->second->surface = nextSurface;
    const int width = count >= 3 ? Int(env, args[2]) : 0;
    const int height = count >= 4 ? Int(env, args[3]) : 0;
    if (width > 0 && height > 0) {
        {
            std::lock_guard<std::mutex> lock(it->second->stateMutex);
            it->second->surfaceWidth = width;
            it->second->surfaceHeight = height;
        }
        const auto size = std::to_string(width) + "x" + std::to_string(height);
        const char* sizeVal = size.c_str();
        mpv.property(it->second->handle, 2, "ohos-surface-size", MPV_FORMAT_STRING, &sizeVal);
    }
    return Boolean(env, true);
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
    return Boolean(env, mpv.property(it->second->handle, 3, "panscan", MPV_FORMAT_DOUBLE, &panscan) >= 0);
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
    return Boolean(env, mpv.property(it->second->handle, 0, "video-zoom", MPV_FORMAT_DOUBLE, &zoom) >= 0);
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
    const int status = mpv.property(it->second->handle, 0, "vid", MPV_FORMAT_STRING, &value);
    if (status >= 0) {
        int sw = 0;
        int sh = 0;
        {
            std::lock_guard<std::mutex> lock(it->second->stateMutex);
            it->second->videoOutputEnabled = enabled;
            sw = it->second->surfaceWidth;
            sh = it->second->surfaceHeight;
        }
        const char* readahead = enabled ? "8" : "3";
        mpv.property(it->second->handle, 0, "demuxer-readahead-secs", MPV_FORMAT_STRING, &readahead);
        if (enabled && sw > 0 && sh > 0) {
            const auto size = std::to_string(sw) + "x" + std::to_string(sh);
            const char* sizeValue = size.c_str();
            mpv.property(it->second->handle, 2, "ohos-surface-size", MPV_FORMAT_STRING, &sizeValue);
        }
        if (mpv.wakeup) {
            mpv.wakeup(it->second->handle);
        }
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
    auto& player = *it->second;
    {
        std::lock_guard<std::mutex> lock(player.stateMutex);
        if (player.completed || player.error < 0) {
            return Boolean(env, false);
        }
    }
    const auto target = std::to_string(seconds);
    // Keep exact hr-seek ("absolute" with hr-seek=yes) so separate external audio-files tracks
    // stay frame-synchronized with video after seeks and non-zero start resumes.
    const char* command[] = {"seek", target.c_str(), "absolute", nullptr};
    const uint64_t seekId = ++nextSeekReplyId;
    const int status = mpv.command(player.handle, seekId, command);
    if (status >= 0) {
        std::lock_guard<std::mutex> lock(player.stateMutex);
        player.preSeekPosition = player.position;
        player.seeking = true;
        player.seekReplyReceived = false;
        player.seekRestartSeen = false;
        player.lastTimePos = -1;
        player.activeSeekId = seekId;
        player.seekStartedAt = std::chrono::steady_clock::now();
        player.completed = false;
        player.position = seconds;
    }
    if (status >= 0 && mpv.wakeup) {
        mpv.wakeup(player.handle);
    }
    return Boolean(env, status >= 0);
}

napi_value ReplaceMedia(napi_env env, napi_callback_info info)
{
    size_t count = 4;
    napi_value args[4];
    napi_get_cb_info(env, info, &count, args, nullptr, nullptr);
    double startSeconds = 0;
    if (count < 4 || napi_get_value_double(env, args[3], &startSeconds) != napi_ok ||
        !std::isfinite(startSeconds) || startSeconds < 0) {
        return Boolean(env, false);
    }
    const auto it = players.find(Int(env, args[0]));
    if (it == players.end()) {
        return Boolean(env, false);
    }
    auto& player = *it->second;
    {
        std::lock_guard<std::mutex> lock(player.stateMutex);
        if (player.error < 0) {
            return Boolean(env, false);
        }
    }
    const auto url = String(env, args[1]);
    const auto audioUrl = String(env, args[2]);
    const bool isBridgeUrl = (url.rfind("http://", 0) == 0 || url.rfind("https://", 0) == 0) &&
        (url.find("/api/v1/media/proxy?") != std::string::npos || url.find("/api/v1/stream/") != std::string::npos);
    const bool isNativeStream = IsNativeStreamUrl(url);
    const bool isDirectYouTube = IsDirectGoogleVideoUrl(url);
    const bool isLocalFile = IsPrivateShortsCache(url) || IsPrivateDownload(url);
    if (!isBridgeUrl && !isNativeStream && !isDirectYouTube && !isLocalFile && url.rfind("http://127.0.0.1:", 0) != 0) {
        return Boolean(env, false);
    }
    const bool isDirectAudio = IsDirectGoogleVideoUrl(audioUrl);
    if (isDirectYouTube || isDirectAudio) {
        const char* ua = DirectGoogleVideoUserAgent(isDirectYouTube ? url : audioUrl);
        mpv.property(player.handle, 0, "user-agent", MPV_FORMAT_STRING, &ua);
    }
    if (!isNativeStream && (!isLocalFile || (!audioUrl.empty() && !IsNativeStreamUrl(audioUrl) &&
        !IsPrivateShortsCache(audioUrl) && !IsPrivateDownload(audioUrl)))) {
        const char* lavfReconnect = "reconnect=1,reconnect_streamed=1,reconnect_on_network_error=1,reconnect_on_http_error=5xx,reconnect_delay_max=2";
        const char* netTimeout = "8";
        mpv.property(player.handle, 0, "stream-lavf-o", MPV_FORMAT_STRING, &lavfReconnect);
        mpv.property(player.handle, 0, "network-timeout", MPV_FORMAT_STRING, &netTimeout);
    } else {
        const char* emptyOpt = "";
        mpv.property(player.handle, 0, "stream-lavf-o", MPV_FORMAT_STRING, &emptyOpt);
    }
    const bool replaceVodMasterHls = (isBridgeUrl || url.rfind("http://127.0.0.1:", 0) == 0) &&
        url.find("/master.m3u8") != std::string::npos;
    const bool replaceProxyHls = (isBridgeUrl || isDirectYouTube || url.rfind("http://127.0.0.1:", 0) == 0) &&
        (replaceVodMasterHls ||
         url.find("&hls=1") != std::string::npos ||
         url.find("hls_variant") != std::string::npos ||
         url.find("hls_playlist") != std::string::npos ||
         url.find("yt_live_broadcast") != std::string::npos ||
         url.find(".m3u8") != std::string::npos);
    const char* nextProbe = replaceProxyHls ? "1048576" : "262144";
    const char* nextAnalyze = replaceProxyHls ? "1.5" : (isLocalFile ? "0.3" : "0.5");
    const char* nextDemuxOpt = replaceVodMasterHls
        ? "allowed_extensions=ALL,allowed_segment_extensions=ALL,extension_picky=0"
        : (replaceProxyHls
            ? "live_start_index=-3,allowed_extensions=ALL,allowed_segment_extensions=ALL,extension_picky=0"
            : "");
    mpv.property(player.handle, 0, "demuxer-lavf-probesize", MPV_FORMAT_STRING, &nextProbe);
    mpv.property(player.handle, 0, "demuxer-lavf-analyzeduration", MPV_FORMAT_STRING, &nextAnalyze);
    mpv.property(player.handle, 0, "demuxer-lavf-o", MPV_FORMAT_STRING, &nextDemuxOpt);
    // Keep demuxer cache sizing aligned when reusing a player across local Shorts cache and network streams.
    const bool replaceNetwork = !isLocalFile || (!audioUrl.empty() && !IsPrivateShortsCache(audioUrl) && !IsPrivateDownload(audioUrl));
    const char* nextCache = replaceNetwork ? "yes" : "auto";
    const char* nextCachePauseInit = "no";
    const char* nextCacheSecs = replaceNetwork ? "14" : "10";
    const char* nextReadahead = replaceNetwork ? "10" : "8";
    const char* nextMaxBytes = replaceNetwork ? "16MiB" : "4MiB";
    const char* nextBackBytes = replaceNetwork ? "4MiB" : "2MiB";
    mpv.property(player.handle, 0, "cache", MPV_FORMAT_STRING, &nextCache);
    mpv.property(player.handle, 0, "cache-pause-initial", MPV_FORMAT_STRING, &nextCachePauseInit);
    mpv.property(player.handle, 0, "cache-secs", MPV_FORMAT_STRING, &nextCacheSecs);
    mpv.property(player.handle, 0, "demuxer-readahead-secs", MPV_FORMAT_STRING, &nextReadahead);
    mpv.property(player.handle, 0, "demuxer-max-bytes", MPV_FORMAT_STRING, &nextMaxBytes);
    mpv.property(player.handle, 0, "demuxer-max-back-bytes", MPV_FORMAT_STRING, &nextBackBytes);
    bool hadSw4kCap = false;
    bool hadHwdecFallback = false;
    bool hadSwFramedrop = false;
    {
        std::lock_guard<std::mutex> lock(player.stateMutex);
        player.started = false;
        player.replacingMedia = true;
        player.completed = false;
        player.error = 0;
        player.seeking = false;
        player.activeSeekId = 0;
        player.seekReplyReceived = false;
        player.seekRestartSeen = false;
        player.droppedFrames = 0;
        player.decoderDroppedFrames = 0;
        player.dropSampleStartPos = -1.0;
        player.dropSampleBaseline = 0;
        player.height = 0;
        player.width = 0;
        player.displayHeight = 0;
        player.hdrOutput = false;
        player.hdrSource = false;
        player.srcGamma.clear();
        hadHwdecFallback = player.hardwareDecodeRequested && player.hwdecFallbackTriggered;
        player.hwdecFallbackTriggered = false;
        hadSwFramedrop = player.hardwareDecodeRequested && player.swFramedropApplied;
        player.swFramedropApplied = !player.hardwareDecodeRequested;
        player.hwdecCurrent.clear();
        hadSw4kCap = player.sw4kFpsCapped;
        player.sw4kFpsCapped = false;
        player.lastTimePos = -1;
        player.position = startSeconds;
    }
    if (hadHwdecFallback) {
        const char* hwCopy = "ohcodec-copy";
        const char* hwFramedrop = "vo";
        mpv.property(player.handle, 0, "hwdec", MPV_FORMAT_STRING, &hwCopy);
        mpv.property(player.handle, 0, "framedrop", MPV_FORMAT_STRING, &hwFramedrop);
    } else if (hadSwFramedrop) {
        const char* hwFramedrop = "vo";
        mpv.property(player.handle, 0, "framedrop", MPV_FORMAT_STRING, &hwFramedrop);
    }
    if (hadSw4kCap) {
        const char* emptyVf = "";
        const char* skipNonref = "nonref";
        mpv.property(player.handle, 0, "vf", MPV_FORMAT_STRING, &emptyVf);
        mpv.property(player.handle, 0, "vd-lavc-skiploopfilter", MPV_FORMAT_STRING, &skipNonref);
    }
    const auto startStr = std::to_string(startSeconds);
    const char* setStart[] = {"set", "start", startStr.c_str(), nullptr};
    mpv.command(player.handle, 0, setStart);
    mpv_node elem {};
    mpv_node_list list {};
    if (!audioUrl.empty() &&
        (audioUrl.rfind("http://", 0) == 0 || audioUrl.rfind("https://", 0) == 0 ||
         IsNativeStreamUrl(audioUrl) || IsPrivateShortsCache(audioUrl) || IsPrivateDownload(audioUrl))) {
        elem.format = MPV_FORMAT_STRING;
        elem.u.string = const_cast<char*>(audioUrl.c_str());
        list.num = 1;
        list.values = &elem;
    } else {
        list.num = 0;
        list.values = nullptr;
    }
    mpv_node root {};
    root.format = MPV_FORMAT_NODE_ARRAY;
    root.u.list = &list;
    const int arc = mpv.property(player.handle, 0, "audio-files", MPV_FORMAT_NODE, &root);
    {
        std::lock_guard<std::mutex> lock(player.stateMutex);
        player.pendingAudioUrl = (arc < 0 && list.num == 1) ? audioUrl : "";
    }
    const char* load[] = {"loadfile", url.c_str(), "replace", nullptr};
    const int status = mpv.command(player.handle, 1, load);
    if (status < 0) {
        std::lock_guard<std::mutex> lock(player.stateMutex);
        player.replacingMedia = false;
        return Boolean(env, false);
    }
    if (mpv.wakeup) {
        mpv.wakeup(player.handle);
    }
    return Boolean(env, true);
}

napi_value DetachSurface(napi_env env, napi_callback_info info)
{
    size_t count = 1;
    napi_value args[1];
    napi_get_cb_info(env, info, &count, args, nullptr, nullptr);
    const auto it = players.find(count ? Int(env, args[0]) : 0);
    if (it == players.end()) {
        return Boolean(env, false);
    }
    const char* noVid = "no";
    mpv.property(it->second->handle, 0, "vid", MPV_FORMAT_STRING, &noVid);
    {
        std::lock_guard<std::mutex> lock(it->second->stateMutex);
        it->second->videoOutputEnabled = false;
    }
    return Boolean(env, true);
}

napi_value Release(napi_env env, napi_callback_info info)
{
    size_t count = 1;
    napi_value args[1];
    napi_get_cb_info(env, info, &count, args, nullptr, nullptr);
    const auto it = players.find(count ? Int(env, args[0]) : 0);
    if (it != players.end()) {
        auto player = std::move(it->second);
        players.erase(it);
        RetirePlayer(std::move(player));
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
    if (codec == "hevc") {
        mime = OH_AVCODEC_MIMETYPE_VIDEO_HEVC;
    } else if (codec == "avc") {
        mime = OH_AVCODEC_MIMETYPE_VIDEO_AVC;
    } else {
        return Boolean(env, false);
    }
    auto* cap = mime ? OH_AVCodec_GetCapabilityByCategory(mime, false, HARDWARE) : nullptr;
    const bool supported = cap && OH_AVCapability_AreVideoSizeAndFrameRateSupported(cap, Int(env, args[1]),
        Int(env, args[2]), Int(env, args[3]));
    return Boolean(env, supported);
}

napi_value PreloadEngine(napi_env env, napi_callback_info)
{
    std::call_once(mpvPreloadOnce, [] {
        std::thread([] {
            EnsureMpvLoaded();
            qtube_stream::YtStreamRegistry::Instance().IsAvailable();
        }).detach();
    });
    return Boolean(env, true);
}

napi_value SupportsNativeStreamEngine(napi_env env, napi_callback_info)
{
    const bool ok = EnsureMpvLoaded() && mpv.streamCbAddRo != nullptr &&
        qtube_stream::YtStreamRegistry::Instance().IsAvailable();
    return Boolean(env, ok);
}

napi_value RegisterNativeStream(napi_env env, napi_callback_info info)
{
    size_t count = 6;
    napi_value args[6];
    napi_get_cb_info(env, info, &count, args, nullptr, nullptr);
    if (count < 2) {
        return CreateString(env, "");
    }
    const std::string url = String(env, args[0]);
    const std::string userAgent = String(env, args[1]);
    double clen = 0;
    if (count >= 3) {
        napi_get_value_double(env, args[2], &clen);
    }
    const std::string mimeType = count >= 4 ? String(env, args[3]) : std::string();
    const std::string cookieHeader = count >= 5 ? String(env, args[4]) : std::string();
    bool sendWebOrigin = false;
    if (count >= 6) {
        napi_get_value_bool(env, args[5], &sendWebOrigin);
    }
    const int64_t contentLength = (std::isfinite(clen) && clen > 0) ? static_cast<int64_t>(clen) : 0;
    const std::string uri = qtube_stream::YtStreamRegistry::Instance().Register(
        url, userAgent, contentLength, mimeType, cookieHeader, sendWebOrigin);
    return CreateString(env, uri);
}

napi_value HasNativeStream(napi_env env, napi_callback_info info)
{
    size_t count = 1;
    napi_value args[1];
    napi_get_cb_info(env, info, &count, args, nullptr, nullptr);
    if (count < 1) {
        return Boolean(env, false);
    }
    return Boolean(env, qtube_stream::YtStreamRegistry::Instance().HasStream(String(env, args[0])));
}

napi_value WarmNativeStreamHead(napi_env env, napi_callback_info info)
{
    size_t count = 2;
    napi_value args[2];
    napi_get_cb_info(env, info, &count, args, nullptr, nullptr);
    if (count < 1) {
        return Boolean(env, false);
    }
    const std::string uri = String(env, args[0]);
    double bytes = 512 * 1024;
    if (count >= 2 && napi_get_value_double(env, args[1], &bytes) == napi_ok && std::isfinite(bytes) && bytes > 0) {
        // valid override
    } else {
        bytes = 512 * 1024;
    }
    qtube_stream::YtStreamRegistry::Instance().WarmHeadAsync(uri, static_cast<size_t>(bytes));
    return Boolean(env, true);
}

napi_value ClearNativeStreams(napi_env env, napi_callback_info)
{
    qtube_stream::YtStreamRegistry::Instance().ClearAll();
    return Boolean(env, true);
}

napi_value ResetNativeStreamSession(napi_env env, napi_callback_info)
{
    qtube_stream::YtStreamRegistry::Instance().ResetSession(nullptr, "foreground-reset");
    return Boolean(env, true);
}

napi_value Register(napi_env env, napi_value exports)
{
    napi_property_descriptor bindings[] = {
        {"preloadEngine", nullptr, PreloadEngine, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"supportsNativeStreamEngine", nullptr, SupportsNativeStreamEngine, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"registerNativeStream", nullptr, RegisterNativeStream, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"hasNativeStream", nullptr, HasNativeStream, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"warmNativeStreamHead", nullptr, WarmNativeStreamHead, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"clearNativeStreams", nullptr, ClearNativeStreams, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"resetNativeStreamSession", nullptr, ResetNativeStreamSession, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"supportsVideoHardware", nullptr, SupportsVideoHardware, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"create", nullptr, Create, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setEventCallback", nullptr, SetEventCallback, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"swapSurface", nullptr, SwapSurface, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"poll", nullptr, Poll, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setPlaying", nullptr, Playing, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setVolume", nullptr, SetVolume, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setSpeed", nullptr, SetSpeed, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setAudioDelay", nullptr, SetAudioDelay, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"resize", nullptr, Resize, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setCover", nullptr, SetCover, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setZoom", nullptr, SetZoom, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setVideoOutput", nullptr, SetVideoOutput, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"seek", nullptr, Seek, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"replaceMedia", nullptr, ReplaceMedia, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"detachSurface", nullptr, DetachSurface, nullptr, nullptr, nullptr, napi_default, nullptr},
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
