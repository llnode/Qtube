#pragma once

#include "third_party/mpv/client.h"
#include <RemoteCommunicationKit/rcp.h>
#include <dlfcn.h>
#include <hilog/log.h>

#include <algorithm>
#include <atomic>
#include <cctype>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <future>
#include <list>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

namespace qtube_stream {

constexpr unsigned int kStreamLogDomain = 0;
constexpr const char* kStreamLogTag = "QtubeNativeStream";

// Exact libmpv 2.x stream_cb ABI (mpv/stream_cb.h)
using mpv_stream_cb_read_fn = int64_t (*)(void* cookie, char* buf, uint64_t nbytes);
using mpv_stream_cb_seek_fn = int64_t (*)(void* cookie, int64_t offset);
using mpv_stream_cb_size_fn = int64_t (*)(void* cookie);
using mpv_stream_cb_close_fn = void (*)(void* cookie);
using mpv_stream_cb_cancel_fn = void (*)(void* cookie);

struct mpv_stream_cb_info {
    void* cookie;
    mpv_stream_cb_read_fn read_fn;
    mpv_stream_cb_seek_fn seek_fn;
    mpv_stream_cb_size_fn size_fn;
    mpv_stream_cb_close_fn close_fn;
    mpv_stream_cb_cancel_fn cancel_fn;
};

using mpv_stream_cb_open_ro_fn = int (*)(void* user_data, char* uri, mpv_stream_cb_info* info);
using mpv_stream_cb_add_ro_fn = int (*)(mpv_handle* ctx, const char* protocol, void* user_data,
    mpv_stream_cb_open_ro_fn open_fn);

struct RcpApi {
    decltype(&HMS_Rcp_CreateSession) createSession = nullptr;
    decltype(&HMS_Rcp_CloseSession) closeSession = nullptr;
    decltype(&HMS_Rcp_CreateRequest) createRequest = nullptr;
    decltype(&HMS_Rcp_DestroyRequest) destroyRequest = nullptr;
    decltype(&HMS_Rcp_CreateHeaders) createHeaders = nullptr;
    decltype(&HMS_Rcp_DestroyHeaders) destroyHeaders = nullptr;
    decltype(&HMS_Rcp_SetHeaderValue) setHeaderValue = nullptr;
    decltype(&HMS_Rcp_GetHeaderValue) getHeaderValue = nullptr;
    decltype(&HMS_Rcp_FetchSync) fetchSync = nullptr;
    decltype(&HMS_Rcp_CancelRequest) cancelRequest = nullptr;

    bool loaded = false;

    bool EnsureLoaded()
    {
        static std::once_flag once;
        std::call_once(once, [this] {
            void* lib = dlopen("librcp_c.so", RTLD_LAZY | RTLD_LOCAL);
            if (!lib) {
                OH_LOG_Print(LOG_APP, LOG_WARN, kStreamLogDomain, kStreamLogTag,
                    "librcp_c.so unavailable; native stream engine disabled: %{public}s", dlerror());
                return;
            }
            loaded = Sym(lib, createSession, "HMS_Rcp_CreateSession") &&
                Sym(lib, closeSession, "HMS_Rcp_CloseSession") &&
                Sym(lib, createRequest, "HMS_Rcp_CreateRequest") &&
                Sym(lib, destroyRequest, "HMS_Rcp_DestroyRequest") &&
                Sym(lib, createHeaders, "HMS_Rcp_CreateHeaders") &&
                Sym(lib, destroyHeaders, "HMS_Rcp_DestroyHeaders") &&
                Sym(lib, setHeaderValue, "HMS_Rcp_SetHeaderValue") &&
                Sym(lib, getHeaderValue, "HMS_Rcp_GetHeaderValue") &&
                Sym(lib, fetchSync, "HMS_Rcp_FetchSync") &&
                Sym(lib, cancelRequest, "HMS_Rcp_CancelRequest");
            if (loaded) {
                OH_LOG_Print(LOG_APP, LOG_INFO, kStreamLogDomain, kStreamLogTag,
                    "HMS librcp_c.so loaded (HTTP/2+3 native zero-copy stream engine ready)");
            }
        });
        return loaded;
    }

    template<typename T>
    static bool Sym(void* lib, T& out, const char* name)
    {
        out = reinterpret_cast<T>(dlsym(lib, name));
        return out != nullptr;
    }
};

inline RcpApi& GetRcpApi()
{
    static auto* api = new RcpApi();
    return *api;
}

inline bool IsAllowedGoogleVideoHttps(const std::string& url)
{
    if (url.rfind("https://", 0) != 0) {
        return false;
    }
    const size_t slash = url.find('/', 8);
    if (slash == std::string::npos || slash <= 8) {
        return false;
    }
    std::string host = url.substr(8, slash - 8);
    const size_t colon = host.find(':');
    if (colon != std::string::npos) {
        const std::string port = host.substr(colon + 1);
        if (port.empty() || port.find_first_not_of("0123456789") != std::string::npos) {
            return false;
        }
        host = host.substr(0, colon);
    }
    for (char& c : host) {
        if (c >= 'A' && c <= 'Z') {
            c = static_cast<char>(c - 'A' + 'a');
        }
    }
    if (host.empty() || host[0] == '.' || host.find("..") != std::string::npos ||
        host.find_first_not_of("abcdefghijklmnopqrstuvwxyz0123456789.-") != std::string::npos) {
        return false;
    }
    constexpr char kSuffix[] = ".googlevideo.com";
    constexpr size_t kSuffixLen = sizeof(kSuffix) - 1;
    return host.size() > kSuffixLen &&
        host.compare(host.size() - kSuffixLen, kSuffixLen, kSuffix) == 0;
}

inline int64_t ParseClenFromQuery(const std::string& url)
{
    size_t pos = url.find("clen=");
    while (pos != std::string::npos) {
        const bool leftOk = pos == 0 || url[pos - 1] == '?' || url[pos - 1] == '&';
        if (leftOk) {
            const char* start = url.c_str() + pos + 5;
            char* end = nullptr;
            const long long val = std::strtoll(start, &end, 10);
            if (end && end > start && val > 0) {
                return static_cast<int64_t>(val);
            }
        }
        pos = url.find("clen=", pos + 5);
    }
    return 0;
}

inline bool ParseContentRange(const std::string& cr, int64_t& outStart, int64_t& outEnd, int64_t& outTotal)
{
    outStart = -1;
    outEnd = -1;
    outTotal = -1;
    const size_t b = cr.find("bytes ");
    if (b == std::string::npos) {
        return false;
    }
    const char* p = cr.c_str() + b + 6;
    char* e1 = nullptr;
    const long long s = std::strtoll(p, &e1, 10);
    if (!e1 || *e1 != '-') {
        return false;
    }
    char* e2 = nullptr;
    const long long en = std::strtoll(e1 + 1, &e2, 10);
    if (!e2 || *e2 != '/') {
        return false;
    }
    outStart = static_cast<int64_t>(s);
    outEnd = static_cast<int64_t>(en);
    if (*(e2 + 1) != '*') {
        char* e3 = nullptr;
        const long long tot = std::strtoll(e2 + 1, &e3, 10);
        if (e3 && e3 > e2 + 1 && tot > 0) {
            outTotal = static_cast<int64_t>(tot);
        }
    }
    return true;
}

inline std::string LookupHeaderCaseInsensitive(Rcp_Headers* headers, const char* lowerName, const char* capName)
{
    if (!headers) {
        return {};
    }
    auto& api = GetRcpApi();
    Rcp_HeaderValue* v = api.getHeaderValue(headers, lowerName);
    if (!v && capName) {
        v = api.getHeaderValue(headers, capName);
    }
    if (v && v->value) {
        return std::string(v->value);
    }
    return {};
}

struct NativeStreamEntry {
    std::string token;
    std::string url;
    std::string userAgent;
    std::string cookieHeader;
    std::string mimeType;
    bool sendWebOrigin = false;
    int64_t contentLength = 0;
    std::chrono::steady_clock::time_point createdAt;

    // Shared RAM head cache (protected by registry mutex when mutated)
    std::shared_ptr<const std::vector<uint8_t>> headBytes;
    bool warming = false;
};

struct ChunkFetchResult {
    int statusCode = 0;
    uint32_t errCode = 0;
    int64_t rangeStart = -1;
    int64_t totalSize = -1;
    bool badContent = false;
    std::string contentType;
    std::vector<uint8_t> data;
};

inline bool IsLikelyTextErrorBody(const char* buf, size_t len)
{
    if (!buf || len == 0) {
        return false;
    }
    // Skip leading ASCII whitespace
    size_t i = 0;
    while (i < len && i < 64 && (buf[i] == ' ' || buf[i] == '\t' || buf[i] == '\r' || buf[i] == '\n')) {
        ++i;
    }
    if (i >= len) {
        return true;
    }
    const char c0 = buf[i];
    // HTML / XML / JSON / HLS playlist signatures
    if (c0 == '<' || c0 == '{' || c0 == '[' ||
        (len - i >= 7 && std::memcmp(buf + i, "#EXTM3U", 7) == 0)) {
        return true;
    }
    // Small plain-text bodies containing purely printable ASCII (error pages / redirect strings)
    if (len < 4096) {
        const size_t checkLen = std::min<size_t>(len - i, 128);
        bool allPrintable = true;
        for (size_t k = 0; k < checkLen; ++k) {
            const unsigned char ch = static_cast<unsigned char>(buf[i + k]);
            if (ch == 0 || (ch < 0x20 && ch != '\r' && ch != '\n' && ch != '\t') || ch >= 0x7f) {
                allPrintable = false;
                break;
            }
        }
        return allPrintable;
    }
    return false;
}

inline std::string ExtractGoogleVideoTextRedirect(const char* buf, size_t len)
{
    if (!buf || len < 16 || len >= 4096) {
        return {};
    }
    size_t i = 0;
    while (i < len && (buf[i] == ' ' || buf[i] == '\t' || buf[i] == '\r' || buf[i] == '\n')) {
        ++i;
    }
    if (len - i < 16 || std::memcmp(buf + i, "https://", 8) != 0) {
        return {};
    }
    size_t j = i;
    while (j < len && buf[j] != '\r' && buf[j] != '\n' && buf[j] != ' ' && buf[j] != '\t') {
        ++j;
    }
    std::string candidate(buf + i, j - i);
    return IsAllowedGoogleVideoHttps(candidate) ? candidate : std::string();
}

struct RcpSessionHolder {
    Rcp_Session* session = nullptr;

    explicit RcpSessionHolder(Rcp_Session* s) : session(s) {}

    ~RcpSessionHolder()
    {
        if (session) {
            auto& api = GetRcpApi();
            if (api.closeSession) {
                Rcp_Session* raw = session;
                api.closeSession(&raw);
            }
            session = nullptr;
        }
    }
};

class YtStreamRegistry {
public:
    static constexpr size_t kMaxEntries = 512;
    static constexpr size_t kMaxTotalHeadBytes = 20 * 1024 * 1024;
    static constexpr size_t kMaxHeadPerEntry = 2 * 1024 * 1024;
    static constexpr int kMaxConcurrentWarms = 3;
    static constexpr auto kEntryTtl = std::chrono::minutes(330);

    static YtStreamRegistry& Instance()
    {
        static auto* inst = new YtStreamRegistry();
        return *inst;
    }

    bool IsAvailable()
    {
        return GetRcpApi().EnsureLoaded() && EnsureSessionHolder() != nullptr;
    }

    std::shared_ptr<RcpSessionHolder> EnsureSessionHolder()
    {
        std::lock_guard<std::mutex> lock(sessionMutex_);
        if (sessionHolder_ && sessionHolder_->session) {
            return sessionHolder_;
        }
        auto& api = GetRcpApi();
        if (!api.EnsureLoaded()) {
            return nullptr;
        }
        if (!cfgInitialized_) {
            std::memset(&reqCfg_, 0, sizeof(reqCfg_));
            reqCfg_.transferConfiguration.autoRedirect = true;
            reqCfg_.transferConfiguration.assumesHTTP3Capable = true;
            reqCfg_.transferConfiguration.timeout.connectMs = 5000;
            reqCfg_.transferConfiguration.timeout.transferMs = 10000;
            reqCfg_.proxyConfiguration.proxyType = RCP_PROXY_SYSTEM;
            reqCfg_.securityConfiguration.remoteValidationType = RCP_REMOTE_VALIDATION_SYSTEM;

            std::memset(&sessCfg_, 0, sizeof(sessCfg_));
            sessCfg_.type = RCP_SESSION_TYPE_HTTP;
            sessCfg_.requestConfiguration = &reqCfg_;
            sessCfg_.connectionConfiguration.maxConnectionsPerHost = 12;
            sessCfg_.connectionConfiguration.maxTotalConnections = 24;
            sessCfg_.connectionConfiguration.maxCacheConnections = 16;
            cfgInitialized_ = true;
        }

        uint32_t errCode = 0;
        Rcp_Session* raw = api.createSession(&sessCfg_, &errCode);
        if (!raw || errCode != 0) {
            OH_LOG_Print(LOG_APP, LOG_WARN, kStreamLogDomain, kStreamLogTag,
                "HMS_Rcp_CreateSession failed err=%{public}u", errCode);
            return nullptr;
        }
        sessionHolder_ = std::make_shared<RcpSessionHolder>(raw);
        OH_LOG_Print(LOG_APP, LOG_INFO, kStreamLogDomain, kStreamLogTag,
            "HMS_Rcp_CreateSession ready (H2/H3 pooled)");
        return sessionHolder_;
    }

    void ResetSession(const std::shared_ptr<RcpSessionHolder>& expected = nullptr, const char* reason = nullptr)
    {
        std::shared_ptr<RcpSessionHolder> retired;
        {
            std::lock_guard<std::mutex> lock(sessionMutex_);
            if (sessionHolder_ && (!expected || sessionHolder_ == expected)) {
                retired = std::move(sessionHolder_);
            }
        }
        if (retired) {
            OH_LOG_Print(LOG_APP, LOG_INFO, kStreamLogDomain, kStreamLogTag,
                "Rotated pooled RCP stream session (%{public}s)", reason ? reason : "reset");
            // Drop retired RcpSessionHolder off the UI main thread so HMS_Rcp_CloseSession never blocks or crashes JS.
            std::thread([old = std::move(retired)]() mutable {
                old.reset();
            }).detach();
        }
    }

    std::string Register(const std::string& url, const std::string& userAgent,
        int64_t contentLength, const std::string& mimeType,
        const std::string& cookieHeader, bool sendWebOrigin)
    {
        if (!IsAllowedGoogleVideoHttps(url)) {
            return {};
        }
        const int64_t resolvedLen = contentLength > 0 ? contentLength : ParseClenFromQuery(url);
        const auto now = std::chrono::steady_clock::now();

        std::lock_guard<std::mutex> lock(mutex_);
        auto urlIt = urlToToken_.find(url);
        if (urlIt != urlToToken_.end()) {
            auto entryIt = entries_.find(urlIt->second);
            if (entryIt != entries_.end() && (now - entryIt->second->createdAt) < kEntryTtl) {
                auto& entry = entryIt->second;
                if (resolvedLen > 0 && entry->contentLength <= 0) {
                    entry->contentLength = resolvedLen;
                }
                if (!userAgent.empty()) {
                    entry->userAgent = userAgent;
                }
                TouchLocked(entry->token);
                return "ytlocal://" + entry->token;
            }
            if (entryIt != entries_.end()) {
                EraseLocked(entryIt->first);
            } else {
                urlToToken_.erase(urlIt);
            }
        }

        const std::string token = "ytc_" + std::to_string(++tokenSeq_);
        auto entry = std::make_shared<NativeStreamEntry>();
        entry->token = token;
        entry->url = url;
        entry->userAgent = userAgent;
        entry->cookieHeader = sendWebOrigin ? cookieHeader : std::string();
        entry->mimeType = mimeType;
        entry->sendWebOrigin = sendWebOrigin;
        entry->contentLength = resolvedLen;
        entry->createdAt = now;

        entries_.emplace(token, entry);
        urlToToken_[url] = token;
        lruOrder_.push_back(token);
        lruPos_[token] = std::prev(lruOrder_.end());
        EvictIfNeededLocked(now);
        return "ytlocal://" + token;
    }

    bool HasStream(const std::string& uriOrToken)
    {
        const std::string token = ExtractToken(uriOrToken);
        if (token.empty()) {
            return false;
        }
        std::lock_guard<std::mutex> lock(mutex_);
        auto it = entries_.find(token);
        if (it == entries_.end()) {
            return false;
        }
        if ((std::chrono::steady_clock::now() - it->second->createdAt) >= kEntryTtl) {
            EraseLocked(token);
            return false;
        }
        TouchLocked(token);
        return true;
    }

    std::shared_ptr<NativeStreamEntry> Lookup(const std::string& uriOrToken)
    {
        const std::string token = ExtractToken(uriOrToken);
        if (token.empty()) {
            return nullptr;
        }
        std::lock_guard<std::mutex> lock(mutex_);
        auto it = entries_.find(token);
        if (it == entries_.end()) {
            return nullptr;
        }
        if ((std::chrono::steady_clock::now() - it->second->createdAt) >= kEntryTtl) {
            EraseLocked(token);
            return nullptr;
        }
        TouchLocked(token);
        return it->second;
    }

    void ClearAll()
    {
        std::lock_guard<std::mutex> lock(mutex_);
        entries_.clear();
        urlToToken_.clear();
        lruOrder_.clear();
        lruPos_.clear();
        totalHeadBytes_ = 0;
    }

    void StoreHeadBytes(const std::shared_ptr<NativeStreamEntry>& entry,
        std::vector<uint8_t>&& data, int64_t discoveredTotal)
    {
        if (!entry || data.empty() || data.size() > kMaxHeadPerEntry) {
            return;
        }
        std::lock_guard<std::mutex> lock(mutex_);
        if (discoveredTotal > 0 && entry->contentLength <= 0) {
            entry->contentLength = discoveredTotal;
        }
        auto it = entries_.find(entry->token);
        if (it == entries_.end() || it->second != entry) {
            return;
        }
        if (entry->headBytes && entry->headBytes->size() >= data.size()) {
            return;
        }
        if (entry->headBytes) {
            totalHeadBytes_ = totalHeadBytes_ >= entry->headBytes->size()
                ? (totalHeadBytes_ - entry->headBytes->size()) : 0;
        }
        const size_t need = data.size();
        for (auto lruIt = lruOrder_.begin();
             lruIt != lruOrder_.end() && (totalHeadBytes_ + need > kMaxTotalHeadBytes);
             ++lruIt) {
            auto eIt = entries_.find(*lruIt);
            if (eIt != entries_.end() && eIt->second != entry && eIt->second->headBytes) {
                const size_t sz = eIt->second->headBytes->size();
                totalHeadBytes_ = totalHeadBytes_ >= sz ? (totalHeadBytes_ - sz) : 0;
                eIt->second->headBytes.reset();
            }
        }
        entry->headBytes = std::make_shared<std::vector<uint8_t>>(std::move(data));
        totalHeadBytes_ += need;
    }

    std::shared_ptr<const std::vector<uint8_t>> WaitOrGetHeadBytes(
        const std::shared_ptr<NativeStreamEntry>& entry, int maxWaitMs)
    {
        std::unique_lock<std::mutex> lock(mutex_);
        if (entry->headBytes) {
            return entry->headBytes;
        }
        if (entry->warming && maxWaitMs > 0) {
            warmCv_.wait_for(lock, std::chrono::milliseconds(maxWaitMs),
                [&] { return !entry->warming || entry->headBytes != nullptr; });
        }
        return entry->headBytes;
    }

    void WarmHeadAsync(const std::string& uriOrToken, size_t wantBytes)
    {
        if (!IsAvailable()) {
            return;
        }
        auto entry = Lookup(uriOrToken);
        if (!entry) {
            return;
        }
        const size_t clamped = std::clamp<size_t>(wantBytes, 65536, kMaxHeadPerEntry);
        size_t target = clamped;
        if (entry->contentLength > 0 && static_cast<size_t>(entry->contentLength) < target) {
            target = static_cast<size_t>(entry->contentLength);
        }
        {
            std::lock_guard<std::mutex> lock(mutex_);
            if (entry->headBytes && entry->headBytes->size() >= target) {
                return;
            }
            if (entry->warming || activeWarms_ >= kMaxConcurrentWarms) {
                return;
            }
            entry->warming = true;
            ++activeWarms_;
        }
        std::thread([this, entry, target] {
            try {
                ChunkFetchResult res = FetchRangeSync(entry, 0, static_cast<int64_t>(target) - 1, nullptr, nullptr);
                if (!res.badContent && (res.statusCode == 206 || res.statusCode == 200) && !res.data.empty()) {
                    if (res.data.size() > target) {
                        res.data.resize(target);
                    }
                    StoreHeadBytes(entry, std::move(res.data), res.totalSize);
                }
            } catch (...) {
            }
            {
                std::lock_guard<std::mutex> lock(mutex_);
                entry->warming = false;
                if (activeWarms_ > 0) {
                    --activeWarms_;
                }
            }
            warmCv_.notify_all();
        }).detach();
    }

    ChunkFetchResult FetchRangeSync(
        const std::shared_ptr<NativeStreamEntry>& entry,
        int64_t start,
        int64_t end,
        std::atomic<bool>* cancelFlag,
        std::mutex* reqMutex,
        Rcp_Request** activeReqSlot = nullptr,
        std::shared_ptr<RcpSessionHolder>* activeSessSlot = nullptr,
        int redirectDepth = 0)
    {
        ChunkFetchResult out {};
        if (!entry || start < 0 || end < start) {
            out.errCode = 401;
            return out;
        }
        if (cancelFlag && cancelFlag->load(std::memory_order_acquire)) {
            out.errCode = 1007900992;
            return out;
        }
        auto& api = GetRcpApi();
        auto holder = EnsureSessionHolder();
        Rcp_Session* sess = holder ? holder->session : nullptr;
        if (!sess) {
            out.errCode = 1007900002;
            return out;
        }

        std::string activeUrl;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            activeUrl = entry->url;
        }
        Rcp_Request* req = api.createRequest(activeUrl.c_str());
        if (!req) {
            out.errCode = 1007900027;
            return out;
        }
        req->method = RCP_METHOD_GET;
        Rcp_Headers* ownedHdrs = nullptr;
        Rcp_Headers* hdrs = req->headers;
        if (!hdrs) {
            ownedHdrs = api.createHeaders();
            hdrs = ownedHdrs;
            req->headers = ownedHdrs;
        }
        if (hdrs) {
            const std::string rangeVal = "bytes=" + std::to_string(start) + "-" + std::to_string(end);
            api.setHeaderValue(hdrs, "Range", rangeVal.c_str());
            if (!entry->userAgent.empty()) {
                api.setHeaderValue(hdrs, "User-Agent", entry->userAgent.c_str());
            }
            api.setHeaderValue(hdrs, "Accept", "*/*");
            api.setHeaderValue(hdrs, "Accept-Encoding", "identity");
            if (entry->sendWebOrigin) {
                api.setHeaderValue(hdrs, "Origin", "https://www.youtube.com");
                api.setHeaderValue(hdrs, "Referer", "https://www.youtube.com/");
                if (!entry->cookieHeader.empty()) {
                    api.setHeaderValue(hdrs, "Cookie", entry->cookieHeader.c_str());
                }
            }
        }

        if (reqMutex && activeReqSlot) {
            std::lock_guard<std::mutex> lock(*reqMutex);
            if (cancelFlag && cancelFlag->load(std::memory_order_acquire)) {
                if (ownedHdrs) {
                    req->headers = nullptr;
                    api.destroyHeaders(ownedHdrs);
                }
                api.destroyRequest(req);
                out.errCode = 1007900992;
                return out;
            }
            *activeReqSlot = req;
            if (activeSessSlot) {
                *activeSessSlot = holder;
            }
        }

        if (start == 0) {
            OH_LOG_Print(LOG_APP, LOG_INFO, kStreamLogDomain, kStreamLogTag,
                "ytlocal fetchSync start token=%{public}s range=0-%{public}lld",
                entry->token.c_str(), static_cast<long long>(end));
        }
        uint32_t errCode = 0;
        Rcp_Response* resp = api.fetchSync(sess, req, &errCode);
        if (start == 0) {
            OH_LOG_Print(LOG_APP, LOG_INFO, kStreamLogDomain, kStreamLogTag,
                "ytlocal fetchSync done token=%{public}s status=%{public}d err=%{public}u bodyLen=%{public}u",
                entry->token.c_str(), resp ? static_cast<int>(resp->statusCode) : 0, errCode,
                resp ? resp->body.length : 0U);
        }

        if (reqMutex && activeReqSlot) {
            std::lock_guard<std::mutex> lock(*reqMutex);
            *activeReqSlot = nullptr;
            if (activeSessSlot) {
                activeSessSlot->reset();
            }
        }

        if (!resp && errCode != 0 && errCode != 1007900992 &&
            !(cancelFlag && cancelFlag->load(std::memory_order_acquire))) {
            // Evict potentially poisoned/half-open pooled sockets (e.g. 1007900028 after VPN/background).
            ResetSession(holder, "transport-error");
        }

        std::string textRedirectUrl;
        out.errCode = errCode;
        if (resp) {
            out.statusCode = static_cast<int>(resp->statusCode);
            const std::string ctype = LookupHeaderCaseInsensitive(resp->headers, "content-type", "Content-Type");
            out.contentType = ctype;
            if (!ctype.empty()) {
                std::string low = ctype;
                for (char& c : low) {
                    if (c >= 'A' && c <= 'Z') c = static_cast<char>(c - 'A' + 'a');
                }
                const bool hardBadCt = low.rfind("text/html", 0) == 0 ||
                    low.rfind("application/json", 0) == 0 ||
                    low.rfind("application/xml", 0) == 0 ||
                    low.rfind("application/vnd.apple.mpegurl", 0) == 0 ||
                    low.rfind("application/x-mpegurl", 0) == 0;
                if (hardBadCt) {
                    out.badContent = true;
                } else if (low.rfind("text/", 0) == 0) {
                    // Some googlevideo.com edges tag valid binary HTTP 206 media chunks as text/plain,
                    // while others return a tiny text/plain redirect URL or ASCII error body.
                    if (resp->body.buffer && resp->body.length > 0) {
                        textRedirectUrl = ExtractGoogleVideoTextRedirect(resp->body.buffer, resp->body.length);
                        if (!textRedirectUrl.empty() || IsLikelyTextErrorBody(resp->body.buffer, resp->body.length)) {
                            out.badContent = true;
                        }
                    } else {
                        out.badContent = true;
                    }
                }
            }
            const std::string cr = LookupHeaderCaseInsensitive(resp->headers, "content-range", "Content-Range");
            if (!cr.empty()) {
                int64_t crS = -1, crE = -1, crT = -1;
                if (ParseContentRange(cr, crS, crE, crT)) {
                    out.rangeStart = crS;
                    if (crT > 0) {
                        out.totalSize = crT;
                    }
                }
            }
            if (out.totalSize <= 0 && out.statusCode == 200 && start == 0) {
                const std::string cl = LookupHeaderCaseInsensitive(resp->headers, "content-length", "Content-Length");
                if (!cl.empty()) {
                    const long long v = std::strtoll(cl.c_str(), nullptr, 10);
                    if (v > 0) {
                        out.totalSize = static_cast<int64_t>(v);
                    }
                }
            }
            if (!out.badContent && resp->body.buffer && resp->body.length > 0) {
                const size_t expected = static_cast<size_t>(end - start + 1);
                const size_t take = std::min<size_t>(resp->body.length, expected);
                out.data.resize(take);
                std::memcpy(out.data.data(), resp->body.buffer, take);
            }
            if (resp->destroyResponse) {
                resp->destroyResponse(resp);
            }
        }

        if (ownedHdrs) {
            // Detach before destroying request so HMS_Rcp_DestroyRequest cannot double-free headers.
            req->headers = nullptr;
            api.destroyHeaders(ownedHdrs);
        }
        api.destroyRequest(req);
        if (!textRedirectUrl.empty() && redirectDepth < 2 &&
            !(cancelFlag && cancelFlag->load(std::memory_order_acquire))) {
            {
                std::lock_guard<std::mutex> lock(mutex_);
                entry->url = textRedirectUrl;
            }
            OH_LOG_Print(LOG_APP, LOG_INFO, kStreamLogDomain, kStreamLogTag,
                "ytlocal following text/plain googlevideo redirect hop=%{public}d token=%{public}s",
                redirectDepth + 1, entry->token.c_str());
            return FetchRangeSync(entry, start, end, cancelFlag, reqMutex, activeReqSlot, activeSessSlot, redirectDepth + 1);
        }
        if (start == 0 && (out.errCode != 0 || out.statusCode != 206 || out.badContent)) {
            OH_LOG_Print(LOG_APP, LOG_WARN, kStreamLogDomain, kStreamLogTag,
                "ytlocal fetch range=0-%{public}lld status=%{public}d err=%{public}u bad=%{public}d ct=%{public}s bytes=%{public}zu",
                static_cast<long long>(end), out.statusCode, out.errCode, out.badContent ? 1 : 0,
                out.contentType.c_str(), out.data.size());
        }
        return out;
    }

    void CancelActiveRequest(Rcp_Request* req, const std::shared_ptr<RcpSessionHolder>& owner = nullptr)
    {
        if (!req) {
            return;
        }
        auto& api = GetRcpApi();
        auto holder = owner ? owner : EnsureSessionHolder();
        Rcp_Session* sess = holder ? holder->session : nullptr;
        if (sess && api.cancelRequest) {
            api.cancelRequest(sess, req);
        }
    }

    static std::string ExtractToken(const std::string& uriOrToken)
    {
        constexpr char kScheme[] = "ytlocal://";
        constexpr size_t kSchemeLen = sizeof(kScheme) - 1;
        std::string s = uriOrToken;
        if (s.rfind(kScheme, 0) == 0) {
            s = s.substr(kSchemeLen);
        }
        const size_t q = s.find_first_of("/?#");
        if (q != std::string::npos) {
            s = s.substr(0, q);
        }
        return s;
    }

private:
    std::mutex sessionMutex_;
    // Persistent configs owned by the immortal singleton so HMS_Rcp_CreateSession never holds dangling stack pointers.
    Rcp_Configuration reqCfg_ {};
    Rcp_SessionConfiguration sessCfg_ {};
    bool cfgInitialized_ = false;
    std::shared_ptr<RcpSessionHolder> sessionHolder_;

    std::mutex mutex_;
    std::condition_variable warmCv_;
    std::unordered_map<std::string, std::shared_ptr<NativeStreamEntry>> entries_;
    std::unordered_map<std::string, std::string> urlToToken_;
    std::list<std::string> lruOrder_;
    std::unordered_map<std::string, std::list<std::string>::iterator> lruPos_;
    uint64_t tokenSeq_ = 0;
    size_t totalHeadBytes_ = 0;
    int activeWarms_ = 0;

    void TouchLocked(const std::string& token)
    {
        auto posIt = lruPos_.find(token);
        if (posIt != lruPos_.end()) {
            lruOrder_.splice(lruOrder_.end(), lruOrder_, posIt->second);
        }
    }

    void EraseLocked(const std::string& token)
    {
        auto it = entries_.find(token);
        if (it != entries_.end()) {
            if (it->second->headBytes) {
                const size_t sz = it->second->headBytes->size();
                totalHeadBytes_ = totalHeadBytes_ >= sz ? (totalHeadBytes_ - sz) : 0;
                it->second->headBytes.reset();
            }
            auto uIt = urlToToken_.find(it->second->url);
            if (uIt != urlToToken_.end() && uIt->second == token) {
                urlToToken_.erase(uIt);
            }
            entries_.erase(it);
        }
        auto pIt = lruPos_.find(token);
        if (pIt != lruPos_.end()) {
            lruOrder_.erase(pIt->second);
            lruPos_.erase(pIt);
        }
    }

    void EvictIfNeededLocked(std::chrono::steady_clock::time_point now)
    {
        while (!lruOrder_.empty()) {
            const std::string& oldest = lruOrder_.front();
            auto it = entries_.find(oldest);
            if (it == entries_.end() || (now - it->second->createdAt) >= kEntryTtl || entries_.size() > kMaxEntries) {
                const std::string tok = oldest;
                EraseLocked(tok);
            } else {
                break;
            }
        }
    }
};

struct PrefetchState {
    std::mutex mutex;
    std::condition_variable cv;
    bool done = false;
    ChunkFetchResult result;
};

struct PrefetchSlot {
    int64_t start = -1;
    int64_t end = -1;
    std::shared_ptr<std::atomic<bool>> cancelFlag;
    std::shared_ptr<std::mutex> reqMutex;
    std::shared_ptr<Rcp_Request*> activeReq;
    std::shared_ptr<std::shared_ptr<RcpSessionHolder>> activeSess;
    std::shared_ptr<PrefetchState> state;
};

class YtStreamReader {
public:
    explicit YtStreamReader(std::shared_ptr<NativeStreamEntry> entry)
        : entry_(std::move(entry))
        , totalSize_(entry_ ? entry_->contentLength : 0)
        , isAudio_(entry_ && entry_->mimeType.rfind("audio/", 0) == 0)
    {}

    ~YtStreamReader()
    {
        Cancel();
        DropPrefetch();
    }

    void Cancel()
    {
        cancelled_.store(true, std::memory_order_release);
        std::shared_ptr<PrefetchSlot> waiting;
        std::shared_ptr<PrefetchSlot> pf;
        {
            std::lock_guard<std::mutex> lock(activeReqMutex_);
            if (activeReq_) {
                YtStreamRegistry::Instance().CancelActiveRequest(activeReq_, activeSess_);
            }
            waiting = waitingSlot_;
            pf = prefetch_;
        }
        if (waiting) {
            CancelSlot(waiting.get());
        }
        if (pf && pf.get() != waiting.get()) {
            CancelSlot(pf.get());
        }
    }

    int64_t Size()
    {
        if (totalSize_ > 0) {
            return totalSize_;
        }
        if (entry_->contentLength > 0) {
            totalSize_ = entry_->contentLength;
            return totalSize_;
        }
        // Probe first 256 KiB once to learn exact total size and populate headBytes with init + first frames.
        ChunkFetchResult probe = YtStreamRegistry::Instance().FetchRangeSync(
            entry_, 0, 262143, &cancelled_, &activeReqMutex_, &activeReq_, &activeSess_);
        if (!probe.badContent && (probe.statusCode == 206 || probe.statusCode == 200)) {
            if (probe.totalSize > 0) {
                totalSize_ = probe.totalSize;
                entry_->contentLength = probe.totalSize;
            } else if (probe.statusCode == 200 && !probe.data.empty()) {
                totalSize_ = static_cast<int64_t>(probe.data.size());
                entry_->contentLength = totalSize_;
            }
            if (!probe.data.empty()) {
                YtStreamRegistry::Instance().StoreHeadBytes(entry_, std::move(probe.data), totalSize_);
            }
        }
        return totalSize_ > 0 ? totalSize_ : -1;
    }

    int64_t Seek(int64_t offset)
    {
        if (offset < 0) {
            return MPV_ERROR_GENERIC;
        }
        if (totalSize_ > 0 && offset > totalSize_) {
            offset = totalSize_;
        }
        pos_ = offset;
        // Keep curData if new offset is already inside buffered window; otherwise drop stale prefetch
        // non-blockingly and reset first-chunk sizing so post-seek resume bursts a fast 256 KiB chunk.
        const bool inCur = offset >= curStart_ && offset < curStart_ + static_cast<int64_t>(curData_.size());
        if (!inCur) {
            auto pf = PeekPrefetch();
            const bool inPrefetch = pf && offset >= pf->start && offset <= pf->end;
            if (!inPrefetch) {
                DropPrefetch();
                isFirstChunk_ = true;
            }
        }
        return pos_;
    }

    int64_t Read(char* buf, uint64_t nbytes)
    {
        if (!buf || nbytes == 0) {
            return 0;
        }
        if (cancelled_.load(std::memory_order_acquire)) {
            return -1;
        }
        if (totalSize_ <= 0) {
            Size();
        }
        if (totalSize_ > 0 && pos_ >= totalSize_) {
            return 0; // EOF
        }

        // 1. Serve directly from shared RAM head cache (coalescing with any in-flight warm on byte 0)
        if (pos_ == 0 || (headSnapshot_ && pos_ < static_cast<int64_t>(headSnapshot_->size()))) {
            if (!headSnapshot_) {
                headSnapshot_ = YtStreamRegistry::Instance().WaitOrGetHeadBytes(entry_, 1200);
                if (totalSize_ <= 0 && entry_->contentLength > 0) {
                    totalSize_ = entry_->contentLength;
                }
            }
            if (headSnapshot_ && pos_ < static_cast<int64_t>(headSnapshot_->size())) {
                const int64_t headLen = static_cast<int64_t>(headSnapshot_->size());
                // Launch chunk N+1 prefetch immediately while bursting RAM head bytes into FFmpeg;
                // DropPrefetch() is strictly non-blocking so any MP4 moov-at-EOF seek detaches in 0ms.
                if ((totalSize_ <= 0 || headLen < totalSize_) && !HasPrefetch()) {
                    StartPrefetch(headLen, false);
                }
                const size_t avail = static_cast<size_t>(headLen - pos_);
                const size_t take = std::min<size_t>(avail, static_cast<size_t>(nbytes));
                std::memcpy(buf, headSnapshot_->data() + pos_, take);
                pos_ += static_cast<int64_t>(take);
                isFirstChunk_ = false;
                return static_cast<int64_t>(take);
            }
        }

        // 2. Serve from active chunk buffer
        if (pos_ >= curStart_ && pos_ < curStart_ + static_cast<int64_t>(curData_.size())) {
            const int64_t curLen = static_cast<int64_t>(curData_.size());
            const size_t off = static_cast<size_t>(pos_ - curStart_);
            const size_t avail = curData_.size() - off;
            const size_t take = std::min<size_t>(avail, static_cast<size_t>(nbytes));
            std::memcpy(buf, curData_.data() + off, take);
            pos_ += static_cast<int64_t>(take);
            const int64_t nextPos = curStart_ + curLen;
            if (!HasPrefetch() && (totalSize_ <= 0 || nextPos < totalSize_)) {
                StartPrefetch(nextPos, false);
            }
            return static_cast<int64_t>(take);
        }

        // 3. Refill current chunk from prefetch slot (0ms stall!) or fresh Range request with retries
        if (!FillChunkAt(pos_)) {
            return (totalSize_ > 0 && pos_ >= totalSize_) ? 0 : -1;
        }
        if (curData_.empty()) {
            return 0;
        }
        const int64_t curLen = static_cast<int64_t>(curData_.size());
        const size_t off = static_cast<size_t>(pos_ - curStart_);
        const size_t avail = curData_.size() - off;
        const size_t take = std::min<size_t>(avail, static_cast<size_t>(nbytes));
        std::memcpy(buf, curData_.data() + off, take);
        pos_ += static_cast<int64_t>(take);
        const int64_t nextPos = curStart_ + curLen;
        if (!HasPrefetch() && (totalSize_ <= 0 || nextPos < totalSize_)) {
            StartPrefetch(nextPos, false);
        }
        return static_cast<int64_t>(take);
    }

private:
    std::shared_ptr<NativeStreamEntry> entry_;
    int64_t totalSize_ = 0;
    bool isAudio_ = false;
    bool isFirstChunk_ = true;
    int64_t pos_ = 0;

    std::shared_ptr<const std::vector<uint8_t>> headSnapshot_;
    int64_t curStart_ = 0;
    std::vector<uint8_t> curData_;

    std::shared_ptr<PrefetchSlot> prefetch_;

    std::atomic<bool> cancelled_ {false};
    std::mutex activeReqMutex_;
    Rcp_Request* activeReq_ = nullptr;
    std::shared_ptr<RcpSessionHolder> activeSess_;
    std::shared_ptr<PrefetchSlot> waitingSlot_;

    int64_t SelectChunkSize(bool firstChunk) const
    {
        if (isAudio_) {
            return firstChunk ? 256 * 1024 : 512 * 1024;
        }
        if (totalSize_ > 0 && totalSize_ <= 2 * 1024 * 1024) {
            return 512 * 1024;
        }
        return firstChunk ? 512 * 1024 : 1536 * 1024;
    }

    static void CancelSlot(PrefetchSlot* slot)
    {
        if (!slot) {
            return;
        }
        if (slot->cancelFlag) {
            slot->cancelFlag->store(true, std::memory_order_release);
        }
        if (slot->reqMutex && slot->activeReq) {
            std::lock_guard<std::mutex> lock(*slot->reqMutex);
            if (*slot->activeReq) {
                std::shared_ptr<RcpSessionHolder> owner = slot->activeSess ? *slot->activeSess : nullptr;
                YtStreamRegistry::Instance().CancelActiveRequest(*slot->activeReq, owner);
            }
        }
        if (slot->state) {
            {
                std::lock_guard<std::mutex> lock(slot->state->mutex);
            }
            slot->state->cv.notify_all();
        }
    }

    std::shared_ptr<PrefetchSlot> PeekPrefetch()
    {
        std::lock_guard<std::mutex> lock(activeReqMutex_);
        return prefetch_;
    }

    bool HasPrefetch()
    {
        std::lock_guard<std::mutex> lock(activeReqMutex_);
        return prefetch_ != nullptr;
    }

    std::shared_ptr<PrefetchSlot> TakePrefetch()
    {
        std::lock_guard<std::mutex> lock(activeReqMutex_);
        return std::move(prefetch_);
    }

    // Strictly non-blocking cancel & detach: never blocks libmpv's demuxer thread waiting for a
    // cancelled background RCP transfer to unwind.
    void DropPrefetch()
    {
        auto slot = TakePrefetch();
        CancelSlot(slot.get());
    }

    void StartPrefetch(int64_t startPos, bool firstChunk)
    {
        if (cancelled_.load(std::memory_order_acquire) || HasPrefetch()) {
            return;
        }
        if (totalSize_ > 0 && startPos >= totalSize_) {
            return;
        }
        const int64_t chunkSz = SelectChunkSize(firstChunk);
        const int64_t endPos = totalSize_ > 0
            ? std::min<int64_t>(totalSize_ - 1, startPos + chunkSz - 1)
            : (startPos + chunkSz - 1);
        if (endPos < startPos) {
            return;
        }

        auto slot = std::make_shared<PrefetchSlot>();
        slot->start = startPos;
        slot->end = endPos;
        slot->cancelFlag = std::make_shared<std::atomic<bool>>(false);
        slot->reqMutex = std::make_shared<std::mutex>();
        slot->activeReq = std::make_shared<Rcp_Request*>(nullptr);
        slot->activeSess = std::make_shared<std::shared_ptr<RcpSessionHolder>>();
        slot->state = std::make_shared<PrefetchState>();

        {
            std::lock_guard<std::mutex> lock(activeReqMutex_);
            if (cancelled_.load(std::memory_order_acquire) || prefetch_) {
                return;
            }
            prefetch_ = slot;
        }

        auto entry = entry_;
        auto cFlag = slot->cancelFlag;
        auto rMtx = slot->reqMutex;
        auto aReq = slot->activeReq;
        auto aSess = slot->activeSess;
        auto state = slot->state;
        std::thread([entry, startPos, endPos, cFlag, rMtx, aReq, aSess, state]() {
            ChunkFetchResult res {};
            try {
                res = YtStreamRegistry::Instance().FetchRangeSync(
                    entry, startPos, endPos, cFlag.get(), rMtx.get(), aReq.get(), aSess.get());
            } catch (...) {}
            {
                std::lock_guard<std::mutex> lock(state->mutex);
                state->result = std::move(res);
                state->done = true;
            }
            state->cv.notify_all();
        }).detach();
    }

    bool ValidateChunkResult(const ChunkFetchResult& res, int64_t reqStart) const
    {
        if (res.badContent || res.data.empty()) {
            return false;
        }
        if (reqStart > 0) {
            if (res.statusCode != 206) {
                return false;
            }
            if (res.rangeStart >= 0 && res.rangeStart != reqStart) {
                return false;
            }
            return true;
        }
        if (res.statusCode == 206) {
            return res.rangeStart < 0 || res.rangeStart == 0;
        }
        return res.statusCode == 200;
    }

    bool FillChunkAt(int64_t startPos)
    {
        if (totalSize_ > 0 && startPos >= totalSize_) {
            curStart_ = startPos;
            curData_.clear();
            return false;
        }

        // Consume matching pipelined chunk if available (0ms wait when already completed!)
        // and immediately pipeline chunk N+1 over HTTP/2+3 BEFORE waiting on chunk N so high-RTT
        // links keep 2 chunks in flight concurrently without inter-chunk RTT stalls.
        auto pf = PeekPrefetch();
        if (pf && startPos >= pf->start && startPos <= pf->end) {
            auto slot = TakePrefetch();
            if (!slot) {
                slot = std::move(pf);
            }
            if (slot->start > 0 && (totalSize_ <= 0 || slot->end + 1 < totalSize_)) {
                StartPrefetch(slot->end + 1, false);
            }
            ChunkFetchResult res {};
            if (slot->state) {
                {
                    std::lock_guard<std::mutex> lock(activeReqMutex_);
                    waitingSlot_ = slot;
                }
                if (cancelled_.load(std::memory_order_acquire)) {
                    {
                        std::lock_guard<std::mutex> lock(activeReqMutex_);
                        waitingSlot_.reset();
                    }
                    CancelSlot(slot.get());
                    DropPrefetch();
                    return false;
                }
                {
                    std::unique_lock<std::mutex> lock(slot->state->mutex);
                    slot->state->cv.wait(lock, [&] {
                        return slot->state->done || cancelled_.load(std::memory_order_acquire);
                    });
                    if (slot->state->done) {
                        res = std::move(slot->state->result);
                    }
                }
                {
                    std::lock_guard<std::mutex> lock(activeReqMutex_);
                    waitingSlot_.reset();
                }
                if (cancelled_.load(std::memory_order_acquire)) {
                    CancelSlot(slot.get());
                    DropPrefetch();
                    return false;
                }
            }
            if (!cancelled_.load(std::memory_order_acquire) && ValidateChunkResult(res, slot->start)) {
                if (res.totalSize > 0 && totalSize_ <= 0) {
                    totalSize_ = res.totalSize;
                    entry_->contentLength = res.totalSize;
                }
                curStart_ = slot->start;
                curData_ = std::move(res.data);
                isFirstChunk_ = false;
                if (startPos < curStart_ + static_cast<int64_t>(curData_.size())) {
                    return true;
                }
            } else {
                DropPrefetch();
            }
        } else {
            DropPrefetch();
        }

        // Synchronous fetch with up to 3 transient retries
        for (int attempt = 0; attempt < 3 && !cancelled_.load(std::memory_order_acquire); ++attempt) {
            const int64_t chunkSz = SelectChunkSize(isFirstChunk_);
            const int64_t endPos = totalSize_ > 0
                ? std::min<int64_t>(totalSize_ - 1, startPos + chunkSz - 1)
                : (startPos + chunkSz - 1);
            if (endPos < startPos) {
                return false;
            }
            ChunkFetchResult res = YtStreamRegistry::Instance().FetchRangeSync(
                entry_, startPos, endPos, &cancelled_, &activeReqMutex_, &activeReq_, &activeSess_);
            if (cancelled_.load(std::memory_order_acquire)) {
                return false;
            }
            if (ValidateChunkResult(res, startPos)) {
                if (res.totalSize > 0 && totalSize_ <= 0) {
                    totalSize_ = res.totalSize;
                    entry_->contentLength = res.totalSize;
                }
                if (startPos == 0 && !entry_->headBytes && res.data.size() <= YtStreamRegistry::kMaxHeadPerEntry) {
                    std::vector<uint8_t> copy = res.data;
                    YtStreamRegistry::Instance().StoreHeadBytes(entry_, std::move(copy), totalSize_);
                }
                curStart_ = startPos;
                curData_ = std::move(res.data);
                isFirstChunk_ = false;
                return true;
            }
            // Non-retryable 403/404/410/416 or non-media body -> fail fast
            if (res.badContent || res.statusCode == 403 || res.statusCode == 404 ||
                res.statusCode == 410 || res.statusCode == 416) {
                OH_LOG_Print(LOG_APP, LOG_WARN, kStreamLogDomain, kStreamLogTag,
                    "Fatal HTTP %{public}d (bad=%{public}d ct=%{public}s) at offset %{public}lld",
                    res.statusCode, res.badContent ? 1 : 0, res.contentType.c_str(), static_cast<long long>(startPos));
                return false;
            }
            std::this_thread::sleep_for(std::chrono::milliseconds(200 * (attempt + 1)));
        }
        return false;
    }
};

inline int64_t CbRead(void* cookie, char* buf, uint64_t nbytes)
{
    auto* reader = static_cast<YtStreamReader*>(cookie);
    return reader ? reader->Read(buf, nbytes) : -1;
}

inline int64_t CbSeek(void* cookie, int64_t offset)
{
    auto* reader = static_cast<YtStreamReader*>(cookie);
    return reader ? reader->Seek(offset) : MPV_ERROR_GENERIC;
}

inline int64_t CbSize(void* cookie)
{
    auto* reader = static_cast<YtStreamReader*>(cookie);
    return reader ? reader->Size() : -1;
}

inline void CbCancel(void* cookie)
{
    auto* reader = static_cast<YtStreamReader*>(cookie);
    if (reader) {
        reader->Cancel();
    }
}

inline void CbClose(void* cookie)
{
    auto* reader = static_cast<YtStreamReader*>(cookie);
    delete reader;
}

inline int CbOpenRo(void*, char* uri, mpv_stream_cb_info* info)
{
    if (!uri || !info) {
        return MPV_ERROR_LOADING_FAILED;
    }
    auto entry = YtStreamRegistry::Instance().Lookup(uri);
    if (!entry) {
        OH_LOG_Print(LOG_APP, LOG_WARN, kStreamLogDomain, kStreamLogTag,
            "ytlocal open failed: unknown or expired token %{public}s", uri);
        return MPV_ERROR_LOADING_FAILED;
    }
    OH_LOG_Print(LOG_APP, LOG_INFO, kStreamLogDomain, kStreamLogTag,
        "ytlocal opened token=%{public}s len=%{public}lld mime=%{public}s",
        entry->token.c_str(), static_cast<long long>(entry->contentLength), entry->mimeType.c_str());
    auto* reader = new YtStreamReader(std::move(entry));
    info->cookie = reader;
    info->read_fn = CbRead;
    info->seek_fn = CbSeek;
    info->size_fn = CbSize;
    info->close_fn = CbClose;
    info->cancel_fn = CbCancel;
    return 0;
}

inline bool AttachProtocol(mpv_handle* handle, mpv_stream_cb_add_ro_fn addRoFn)
{
    if (!handle || !addRoFn || !YtStreamRegistry::Instance().IsAvailable()) {
        return false;
    }
    const int rc = addRoFn(handle, "ytlocal", nullptr, CbOpenRo);
    if (rc < 0) {
        OH_LOG_Print(LOG_APP, LOG_WARN, kStreamLogDomain, kStreamLogTag,
            "mpv_stream_cb_add_ro(ytlocal) failed rc=%{public}d", rc);
        return false;
    }
    return true;
}

} // namespace qtube_stream
