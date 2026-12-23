#include <arpa/inet.h>
#include <cerrno>
#include <chrono>
#include <cstring>
#include <fcntl.h>
#include <mutex>
#include <netdb.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <string>
#include <sys/socket.h>
#include <sys/types.h>
#include <unistd.h>
#include <vector>

#include <hilog/log.h>
#include <napi/native_api.h>

#include "libssh2.h"
#include "libssh2_sftp.h"

namespace {

constexpr unsigned int kLogDomain = 0x0000;
constexpr const char* kLogTag = "QtubeSSH";

std::once_flag g_ssh2InitOnce;

void EnsureLibssh2Init() {
  std::call_once(g_ssh2InitOnce, []() {
    libssh2_init(0);
  });
}

void WipeString(std::string& s) {
  if (!s.empty()) {
    volatile char* p = const_cast<volatile char*>(s.data());
    for (size_t i = 0; i < s.size(); ++i) p[i] = 0;
  }
  s.clear();
}

std::string ReadNapiString(napi_env env, napi_value val) {
  size_t len = 0;
  if (napi_get_value_string_utf8(env, val, nullptr, 0, &len) != napi_ok || len == 0) {
    return "";
  }
  std::string out(len, '\0');
  size_t written = 0;
  napi_get_value_string_utf8(env, val, out.data(), len + 1, &written);
  out.resize(written);
  return out;
}

void SetPropString(napi_env env, napi_value obj, const char* key, const std::string& val) {
  napi_value v = nullptr;
  napi_create_string_utf8(env, val.c_str(), val.size(), &v);
  napi_set_named_property(env, obj, key, v);
}

void SetPropBool(napi_env env, napi_value obj, const char* key, bool val) {
  napi_value v = nullptr;
  napi_get_boolean(env, val, &v);
  napi_set_named_property(env, obj, key, v);
}

void SetPropInt32(napi_env env, napi_value obj, const char* key, int32_t val) {
  napi_value v = nullptr;
  napi_create_int32(env, val, &v);
  napi_set_named_property(env, obj, key, v);
}

std::string SafeStrError(int errNum) {
  char errBuf[128] = {};
  if (strerror_r(errNum, errBuf, sizeof(errBuf)) == 0) {
    return std::string(errBuf);
  }
  return "errno=" + std::to_string(errNum);
}

std::string HexEncode(const unsigned char* bytes, size_t len) {
  static constexpr char kHex[] = "0123456789abcdef";
  std::string out;
  out.reserve(len * 2);
  for (size_t i = 0; i < len; ++i) {
    out.push_back(kHex[(bytes[i] >> 4) & 0x0F]);
    out.push_back(kHex[bytes[i] & 0x0F]);
  }
  return out;
}

std::string NormalizeHex(const std::string& input) {
  std::string out;
  out.reserve(input.size());
  for (char c : input) {
    if (c >= '0' && c <= '9') out.push_back(c);
    else if (c >= 'a' && c <= 'f') out.push_back(c);
    else if (c >= 'A' && c <= 'F') out.push_back(static_cast<char>(c - 'A' + 'a'));
  }
  return out;
}

std::string ComputeHostKeySha256Hex(LIBSSH2_SESSION* session) {
  const char* digest = libssh2_hostkey_hash(session, LIBSSH2_HOSTKEY_HASH_SHA256);
  if (!digest) {
    return "";
  }
  return HexEncode(reinterpret_cast<const unsigned char*>(digest), 32);
}

bool VerifyHostKeyPin(
    LIBSSH2_SESSION* session,
    const std::string& expectedSha256,
    std::string& actualOut,
    std::string& errOut) {
  actualOut = ComputeHostKeySha256Hex(session);
  const std::string expected = NormalizeHex(expectedSha256);
  if (expected.empty()) {
    return true;
  }
  if (actualOut.empty() || actualOut != expected) {
    errOut = "SSH 主机指纹不匹配（可能存在中间人攻击或服务器已重装系统）";
    OH_LOG_ERROR(LOG_APP, "SSH host key mismatch expected=%{public}s actual=%{public}s",
                 expected.c_str(), actualOut.c_str());
    return false;
  }
  return true;
}

void AppendHeadTailBuffer(std::string& head, std::string& tail, const char* data, size_t len,
                          size_t headLimit, size_t tailLimit) {
  if (len == 0) return;
  if (head.size() < headLimit) {
    const size_t take = std::min(len, headLimit - head.size());
    head.append(data, take);
    data += take;
    len -= take;
  }
  if (len == 0) return;
  if (len >= tailLimit) {
    tail.assign(data + (len - tailLimit), tailLimit);
    return;
  }
  if (tail.size() + len > tailLimit) {
    const size_t drop = (tail.size() + len) - tailLimit;
    tail.erase(0, drop);
  }
  tail.append(data, len);
}

std::string MergeHeadTail(const std::string& head, const std::string& tail) {
  if (tail.empty()) return head;
  return head + "\n...[middle output truncated]...\n" + tail;
}

int ConnectTcpWithTimeout(const std::string& host, int port, int timeoutMs, std::string& errOut) {
  struct addrinfo hints {};
  hints.ai_family = AF_UNSPEC;
  hints.ai_socktype = SOCK_STREAM;
  struct addrinfo* res = nullptr;
  std::string portStr = std::to_string(port);
  int gai = getaddrinfo(host.c_str(), portStr.c_str(), &hints, &res);
  if (gai != 0 || !res) {
    errOut = std::string("无法解析主机地址: ") + gai_strerror(gai);
    return -1;
  }

  const auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(timeoutMs);
  int sock = -1;
  int lastErr = ETIMEDOUT;
  for (struct addrinfo* rp = res; rp != nullptr; rp = rp->ai_next) {
    const auto remainingMs = std::chrono::duration_cast<std::chrono::milliseconds>(
        deadline - std::chrono::steady_clock::now()).count();
    if (remainingMs <= 0) {
      lastErr = ETIMEDOUT;
      break;
    }
    sock = socket(rp->ai_family, rp->ai_socktype, rp->ai_protocol);
    if (sock < 0) {
      lastErr = errno;
      continue;
    }
    int flags = fcntl(sock, F_GETFL, 0);
    if (flags >= 0) fcntl(sock, F_SETFL, flags | O_NONBLOCK);

    int rc = connect(sock, rp->ai_addr, rp->ai_addrlen);
    if (rc == 0) {
      if (flags >= 0) fcntl(sock, F_SETFL, flags);
      break;
    }
    if (errno == EINPROGRESS) {
      int prc = 0;
      for (;;) {
        const auto left = std::chrono::duration_cast<std::chrono::milliseconds>(
            deadline - std::chrono::steady_clock::now()).count();
        if (left <= 0) {
          prc = 0;
          break;
        }
        struct pollfd pfd {};
        pfd.fd = sock;
        pfd.events = POLLOUT;
        prc = poll(&pfd, 1, static_cast<int>(std::min<long long>(left, 30000)));
        if (prc < 0 && errno == EINTR) continue;
        break;
      }
      if (prc > 0) {
        int soErr = 0;
        socklen_t slen = sizeof(soErr);
        getsockopt(sock, SOL_SOCKET, SO_ERROR, &soErr, &slen);
        if (soErr == 0) {
          if (flags >= 0) fcntl(sock, F_SETFL, flags);
          break;
        }
        lastErr = soErr;
      } else if (prc == 0) {
        lastErr = ETIMEDOUT;
      } else {
        lastErr = errno;
      }
    } else {
      lastErr = errno;
    }
    close(sock);
    sock = -1;
  }
  freeaddrinfo(res);

  if (sock < 0) {
    if (lastErr == ETIMEDOUT) {
      errOut = "SSH 连接超时（请检查 VPS IP、端口与防火墙 22 端口）";
    } else if (lastErr == ECONNREFUSED) {
      errOut = "SSH 连接被拒绝（请确认 SSH 端口正确且 sshd 正在运行）";
    } else {
      errOut = std::string("TCP 连接失败: ") + SafeStrError(lastErr);
    }
    return -1;
  }

  int keepalive = 1;
  setsockopt(sock, SOL_SOCKET, SO_KEEPALIVE, &keepalive, sizeof(keepalive));
  int nodelay = 1;
  setsockopt(sock, IPPROTO_TCP, TCP_NODELAY, &nodelay, sizeof(nodelay));
  return sock;
}

void KbdIntCallback(
    const char* /*name*/,
    int /*name_len*/,
    const char* /*instruction*/,
    int /*instruction_len*/,
    int num_prompts,
    const LIBSSH2_USERAUTH_KBDINT_PROMPT* /*prompts*/,
    LIBSSH2_USERAUTH_KBDINT_RESPONSE* responses,
    void** abstract) {
  const std::string* pwd = (abstract && *abstract) ? reinterpret_cast<const std::string*>(*abstract) : nullptr;
  for (int i = 0; i < num_prompts; ++i) {
    if (pwd && !pwd->empty()) {
      char* copy = static_cast<char*>(malloc(pwd->size() + 1));
      if (copy) {
        memcpy(copy, pwd->data(), pwd->size());
        copy[pwd->size()] = '\0';
        responses[i].text = copy;
        responses[i].length = static_cast<unsigned int>(pwd->size());
      }
    } else {
      responses[i].text = strdup("");
      responses[i].length = 0;
    }
  }
}

bool AuthenticateSession(
    LIBSSH2_SESSION* session,
    const std::string& username,
    const std::string& password,
    std::string& errOut) {
  const char* authList = libssh2_userauth_list(session, username.c_str(), static_cast<unsigned int>(username.size()));
  std::string methods = authList ? authList : "";

  // Try standard password authentication first
  if (methods.empty() || methods.find("password") != std::string::npos) {
    if (libssh2_userauth_password(session, username.c_str(), password.c_str()) == 0) {
      return true;
    }
  }

  // Fallback to PAM keyboard-interactive (common on Debian/Ubuntu/Rocky cloud images)
  if (methods.empty() || methods.find("keyboard-interactive") != std::string::npos) {
    void** absPtr = libssh2_session_abstract(session);
    if (absPtr) *absPtr = const_cast<std::string*>(&password);
    int rc = libssh2_userauth_keyboard_interactive(session, username.c_str(), &KbdIntCallback);
    if (absPtr) *absPtr = nullptr;
    if (rc == 0) {
      return true;
    }
  }

  char* sshErr = nullptr;
  libssh2_session_last_error(session, &sshErr, nullptr, 0);
  if (methods.find("password") == std::string::npos && methods.find("keyboard-interactive") == std::string::npos && !methods.empty()) {
    errOut = "该 VPS 仅允许密钥登录，未开启密码认证（支持列表: " + methods + "）";
  } else {
    errOut = std::string("SSH 认证失败（请检查用户名和密码）") + (sshErr ? (std::string(": ") + sshErr) : "");
  }
  return false;
}

int WaitSocket(int sock, LIBSSH2_SESSION* session, int timeoutMs) {
  struct pollfd pfd {};
  pfd.fd = sock;
  int dir = libssh2_session_block_directions(session);
  pfd.events = 0;
  if (dir & LIBSSH2_SESSION_BLOCK_INBOUND) pfd.events |= POLLIN;
  if (dir & LIBSSH2_SESSION_BLOCK_OUTBOUND) pfd.events |= POLLOUT;
  if (pfd.events == 0) pfd.events = POLLIN;
  int rc = 0;
  do {
    rc = poll(&pfd, 1, timeoutMs);
  } while (rc < 0 && errno == EINTR);
  if (rc > 0 && (pfd.revents & (POLLERR | POLLNVAL))) {
    return -2;
  }
  return rc;
}

// ── Test Connection Async Job ──────────────────────────────────────────

struct TestJob {
  napi_async_work work = nullptr;
  napi_deferred deferred = nullptr;
  std::string host;
  int port = 22;
  std::string username;
  std::string password;
  std::string expectedHostKeySha256;

  bool ok = false;
  std::string banner;
  std::string hostKeySha256;
  std::string error;
};

void ExecuteTestJob(napi_env /*env*/, void* data) {
  auto* job = static_cast<TestJob*>(data);
  EnsureLibssh2Init();

  int sock = ConnectTcpWithTimeout(job->host, job->port, 12000, job->error);
  if (sock < 0) {
    WipeString(job->password);
    return;
  }

  LIBSSH2_SESSION* session = libssh2_session_init();
  if (!session) {
    job->error = "初始化 SSH 会话失败";
    close(sock);
    WipeString(job->password);
    return;
  }
  libssh2_session_set_blocking(session, 1);
  libssh2_session_set_timeout(session, 15000);

  int rc = libssh2_session_handshake(session, sock);
  if (rc != 0) {
    char* sshErr = nullptr;
    libssh2_session_last_error(session, &sshErr, nullptr, 0);
    OH_LOG_ERROR(LOG_APP, "SSH test handshake failed rc=%{public}d err=%{public}s", rc, sshErr ? sshErr : "");
    job->error = std::string("SSH 握手失败: ") + (sshErr ? sshErr : std::to_string(rc));
  } else {
    const char* b = libssh2_session_banner_get(session);
    if (b) job->banner = b;
    if (VerifyHostKeyPin(session, job->expectedHostKeySha256, job->hostKeySha256, job->error) &&
        AuthenticateSession(session, job->username, job->password, job->error)) {
      job->ok = true;
    }
  }

  WipeString(job->password);
  libssh2_session_disconnect(session, "Qtube test complete");
  libssh2_session_free(session);
  close(sock);
}

void CompleteTestJob(napi_env env, napi_status /*status*/, void* data) {
  auto* job = static_cast<TestJob*>(data);
  WipeString(job->password);
  napi_value result = nullptr;
  napi_create_object(env, &result);
  SetPropBool(env, result, "ok", job->ok);
  SetPropString(env, result, "banner", job->banner);
  SetPropString(env, result, "hostKeySha256", job->hostKeySha256);
  SetPropString(env, result, "error", job->error);
  napi_resolve_deferred(env, job->deferred, result);
  napi_delete_async_work(env, job->work);
  delete job;
}

// ── Upload Bundle + Exec Script Async Job (with live line streaming) ───

struct ExecJob {
  napi_async_work work = nullptr;
  napi_deferred deferred = nullptr;
  napi_threadsafe_function logTsfn = nullptr;

  std::string host;
  int port = 22;
  std::string username;
  std::string password;
  std::string expectedHostKeySha256;
  std::string remoteBundlePath;
  std::vector<uint8_t> bundleBytes;
  std::string command;

  bool ok = false;
  int exitCode = -1;
  std::string hostKeySha256;
  std::string stdoutBuf;
  std::string stderrBuf;
  std::string error;
};

void CallJsLogLine(napi_env env, napi_value jsCb, void* /*ctx*/, void* data) {
  auto* line = static_cast<std::string*>(data);
  if (env && jsCb && line) {
    napi_value undefinedVal = nullptr;
    napi_get_undefined(env, &undefinedVal);
    napi_value strVal = nullptr;
    napi_create_string_utf8(env, line->c_str(), line->size(), &strVal);
    napi_call_function(env, undefinedVal, jsCb, 1, &strVal, nullptr);
  }
  delete line;
}

void EmitLogLine(ExecJob* job, const std::string& line) {
  if (!job->logTsfn || line.empty()) return;
  auto* copy = new std::string(line);
  if (napi_call_threadsafe_function(job->logTsfn, copy, napi_tsfn_nonblocking) != napi_ok) {
    delete copy;
  }
}

void FlushLines(ExecJob* job, std::string& pending, const char* chunk, size_t len) {
  pending.append(chunk, len);
  size_t pos = 0;
  while ((pos = pending.find('\n')) != std::string::npos) {
    std::string line = pending.substr(0, pos);
    if (!line.empty() && line.back() == '\r') line.pop_back();
    if (!line.empty()) EmitLogLine(job, line);
    pending.erase(0, pos + 1);
  }
}

bool UploadViaSftp(LIBSSH2_SESSION* session, const std::string& remotePath, const std::vector<uint8_t>& bytes, std::string& errOut) {
  LIBSSH2_SFTP* sftp = libssh2_sftp_init(session);
  if (!sftp) {
    errOut = "SFTP 子系统初始化失败";
    return false;
  }
  LIBSSH2_SFTP_HANDLE* handle = libssh2_sftp_open(
      sftp,
      remotePath.c_str(),
      LIBSSH2_FXF_WRITE | LIBSSH2_FXF_CREAT | LIBSSH2_FXF_TRUNC,
      LIBSSH2_SFTP_S_IRUSR | LIBSSH2_SFTP_S_IWUSR);
  if (!handle) {
    errOut = "无法创建远程临时文件: " + remotePath;
    libssh2_sftp_shutdown(sftp);
    return false;
  }

  size_t offset = 0;
  while (offset < bytes.size()) {
    ssize_t written = libssh2_sftp_write(
        handle,
        reinterpret_cast<const char*>(bytes.data() + offset),
        bytes.size() - offset);
    if (written <= 0) {
      errOut = "上传服务端部署包失败（SFTP 写入中断）";
      libssh2_sftp_close(handle);
      libssh2_sftp_shutdown(sftp);
      return false;
    }
    offset += static_cast<size_t>(written);
  }

  libssh2_sftp_close(handle);
  libssh2_sftp_shutdown(sftp);
  return true;
}

void ExecuteExecJob(napi_env /*env*/, void* data) {
  auto* job = static_cast<ExecJob*>(data);
  EnsureLibssh2Init();

  EmitLogLine(job, "[SSH] 正在连接 " + job->host + ":" + std::to_string(job->port) + " ...");
  int sock = ConnectTcpWithTimeout(job->host, job->port, 15000, job->error);
  if (sock < 0) {
    WipeString(job->password);
    return;
  }

  LIBSSH2_SESSION* session = libssh2_session_init();
  if (!session) {
    job->error = "初始化 SSH 会话失败";
    close(sock);
    WipeString(job->password);
    return;
  }
  libssh2_session_set_blocking(session, 1);
  libssh2_session_set_timeout(session, 30000);
  // IMPORTANT: NEVER call libssh2_keepalive_config() before handshake & userauth!
  // _libssh2_wait_socket() invokes libssh2_keepalive_send() whenever keepalive_interval > 0
  // and keepalive_last_sent == 0, which sends SSH_MSG_GLOBAL_REQUEST mid-KEX and causes OpenSSH [preauth] disconnect.

  int rc = libssh2_session_handshake(session, sock);
  if (rc != 0) {
    char* sshErr = nullptr;
    libssh2_session_last_error(session, &sshErr, nullptr, 0);
    OH_LOG_ERROR(LOG_APP, "SSH exec handshake failed rc=%{public}d err=%{public}s", rc, sshErr ? sshErr : "");
    job->error = std::string("SSH 握手失败: ") + (sshErr ? sshErr : std::to_string(rc));
    WipeString(job->password);
    libssh2_session_free(session);
    close(sock);
    return;
  }

  if (!VerifyHostKeyPin(session, job->expectedHostKeySha256, job->hostKeySha256, job->error)) {
    WipeString(job->password);
    std::vector<uint8_t>().swap(job->bundleBytes);
    libssh2_session_disconnect(session, "hostkey mismatch");
    libssh2_session_free(session);
    close(sock);
    return;
  }

  if (!AuthenticateSession(session, job->username, job->password, job->error)) {
    OH_LOG_ERROR(LOG_APP, "SSH exec auth failed: %{public}s", job->error.c_str());
    WipeString(job->password);
    std::vector<uint8_t>().swap(job->bundleBytes);
    libssh2_session_disconnect(session, "auth failed");
    libssh2_session_free(session);
    close(sock);
    return;
  }
  WipeString(job->password);
  // Safe to enable SSH keepalive ONLY after handshake + authentication have completed.
  libssh2_keepalive_config(session, 1, 20);
  EmitLogLine(job, "[SSH] 认证成功，连接已建立");

  // Upload app-managed deploy bundle tarball via SFTP (zero external repo dependency on VPS)
  if (!job->remoteBundlePath.empty() && !job->bundleBytes.empty()) {
    EmitLogLine(job, "[SSH] 正在上传 Qtube Bridge 部署包 (" + std::to_string(job->bundleBytes.size() / 1024) + " KB)...");
    const bool uploaded = UploadViaSftp(session, job->remoteBundlePath, job->bundleBytes, job->error);
    std::vector<uint8_t>().swap(job->bundleBytes);
    if (!uploaded) {
      libssh2_session_disconnect(session, "sftp failed");
      libssh2_session_free(session);
      close(sock);
      return;
    }
    EmitLogLine(job, "[SSH] 部署包上传完成，开始构建并启动服务...");
  } else {
    std::vector<uint8_t>().swap(job->bundleBytes);
  }

  LIBSSH2_CHANNEL* channel = libssh2_channel_open_session(session);
  if (!channel) {
    job->error = "打开 SSH 执行通道失败";
    libssh2_session_disconnect(session, "channel open failed");
    libssh2_session_free(session);
    close(sock);
    return;
  }

  rc = libssh2_channel_exec(channel, job->command.c_str());
  if (rc != 0) {
    job->error = "启动远程部署命令失败";
    libssh2_channel_free(channel);
    libssh2_session_disconnect(session, "exec failed");
    libssh2_session_free(session);
    close(sock);
    return;
  }

  // Non-blocking read loop for real-time stdout & stderr streaming with keepalive.
  // Preserve both head (64 KB) and tail (192 KB) so QTUBE_INSTALL_RESULT= at end is never truncated.
  libssh2_session_set_blocking(session, 0);
  std::string outPending;
  std::string errPending;
  std::string stdoutHead;
  std::string stdoutTail;
  std::string stderrHead;
  std::string stderrTail;
  char buf[4096];
  const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(600);
  int keepaliveTicks = 0;
  bool ioError = false;
  bool eofSeen = false;
  bool timedOut = false;

  while (true) {
    if (std::chrono::steady_clock::now() >= deadline) {
      timedOut = true;
      job->error = "远程部署执行超时（超过 10 分钟）";
      break;
    }
    bool madeProgress = false;

    for (;;) {
      ssize_t n = libssh2_channel_read(channel, buf, sizeof(buf));
      if (n > 0) {
        madeProgress = true;
        AppendHeadTailBuffer(stdoutHead, stdoutTail, buf, static_cast<size_t>(n), 64 * 1024, 192 * 1024);
        FlushLines(job, outPending, buf, static_cast<size_t>(n));
      } else if (n == LIBSSH2_ERROR_EAGAIN || n == 0) {
        break;
      } else {
        char* sshErr = nullptr;
        libssh2_session_last_error(session, &sshErr, nullptr, 0);
        job->error = std::string("SSH 通道读取中断: ") + (sshErr ? sshErr : std::to_string(n));
        ioError = true;
        break;
      }
    }
    if (ioError) break;

    for (;;) {
      ssize_t n = libssh2_channel_read_stderr(channel, buf, sizeof(buf));
      if (n > 0) {
        madeProgress = true;
        AppendHeadTailBuffer(stderrHead, stderrTail, buf, static_cast<size_t>(n), 32 * 1024, 96 * 1024);
        FlushLines(job, errPending, buf, static_cast<size_t>(n));
      } else if (n == LIBSSH2_ERROR_EAGAIN || n == 0) {
        break;
      } else {
        char* sshErr = nullptr;
        libssh2_session_last_error(session, &sshErr, nullptr, 0);
        job->error = std::string("SSH 错误流读取中断: ") + (sshErr ? sshErr : std::to_string(n));
        ioError = true;
        break;
      }
    }
    if (ioError) break;

    if (libssh2_channel_eof(channel)) {
      eofSeen = true;
      break;
    }

    if (!madeProgress) {
      int wrc = WaitSocket(sock, session, 500);
      if (wrc < 0) {
        job->error = "SSH 底层网络连接异常断开";
        ioError = true;
        break;
      }
      if (++keepaliveTicks >= 30) {
        keepaliveTicks = 0;
        int secToNext = 0;
        int krc = libssh2_keepalive_send(session, &secToNext);
        if (krc != 0 && krc != LIBSSH2_ERROR_EAGAIN) {
          job->error = "SSH 保活心跳失败，连接已断开";
          ioError = true;
          break;
        }
      }
    }
  }

  if (!outPending.empty()) EmitLogLine(job, outPending);
  if (!errPending.empty()) EmitLogLine(job, errPending);
  job->stdoutBuf = MergeHeadTail(stdoutHead, stdoutTail);
  job->stderrBuf = MergeHeadTail(stderrHead, stderrTail);

  if (!ioError && !timedOut) {
    libssh2_session_set_blocking(session, 1);
    libssh2_channel_close(channel);
    libssh2_channel_wait_closed(channel);
    job->exitCode = libssh2_channel_get_exit_status(channel);
    job->ok = (eofSeen && job->exitCode == 0);
    if (!job->ok && job->error.empty()) {
      job->error = "部署脚本退出码非 0（exitCode=" + std::to_string(job->exitCode) + "）";
    }
  } else {
    job->exitCode = -1;
    job->ok = false;
  }

  libssh2_channel_free(channel);
  libssh2_session_disconnect(session, "Qtube deploy complete");
  libssh2_session_free(session);
  close(sock);
}

void CompleteExecJob(napi_env env, napi_status /*status*/, void* data) {
  auto* job = static_cast<ExecJob*>(data);
  WipeString(job->password);
  std::vector<uint8_t>().swap(job->bundleBytes);
  if (job->logTsfn) {
    napi_release_threadsafe_function(job->logTsfn, napi_tsfn_release);
    job->logTsfn = nullptr;
  }
  napi_value result = nullptr;
  napi_create_object(env, &result);
  SetPropBool(env, result, "ok", job->ok);
  SetPropInt32(env, result, "exitCode", job->exitCode);
  SetPropString(env, result, "hostKeySha256", job->hostKeySha256);
  SetPropString(env, result, "stdout", job->stdoutBuf);
  SetPropString(env, result, "stderr", job->stderrBuf);
  SetPropString(env, result, "error", job->error);
  napi_resolve_deferred(env, job->deferred, result);
  napi_delete_async_work(env, job->work);
  delete job;
}

// ── NAPI Entrypoints ───────────────────────────────────────────────────

napi_value NapiTestConnection(napi_env env, napi_callback_info info) {
  size_t argc = 5;
  napi_value args[5] = {};
  napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

  auto* job = new TestJob();
  if (argc >= 1) job->host = ReadNapiString(env, args[0]);
  if (argc >= 2) napi_get_value_int32(env, args[1], &job->port);
  if (argc >= 3) job->username = ReadNapiString(env, args[2]);
  if (argc >= 4) job->password = ReadNapiString(env, args[3]);
  if (argc >= 5) job->expectedHostKeySha256 = ReadNapiString(env, args[4]);
  if (job->port <= 0 || job->port > 65535) job->port = 22;

  napi_value promise = nullptr;
  napi_create_promise(env, &job->deferred, &promise);
  napi_value resourceName = nullptr;
  napi_create_string_utf8(env, "QtubeSshTest", NAPI_AUTO_LENGTH, &resourceName);
  if (napi_create_async_work(env, nullptr, resourceName, ExecuteTestJob, CompleteTestJob, job, &job->work) != napi_ok ||
      napi_queue_async_work(env, job->work) != napi_ok) {
    WipeString(job->password);
    if (job->work) napi_delete_async_work(env, job->work);
    napi_value result = nullptr;
    napi_create_object(env, &result);
    SetPropBool(env, result, "ok", false);
    SetPropString(env, result, "banner", "");
    SetPropString(env, result, "hostKeySha256", "");
    SetPropString(env, result, "error", "无法调度 SSH 异步任务");
    napi_resolve_deferred(env, job->deferred, result);
    delete job;
  }
  return promise;
}

napi_value NapiUploadAndExec(napi_env env, napi_callback_info info) {
  size_t argc = 9;
  napi_value args[9] = {};
  napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

  auto* job = new ExecJob();
  if (argc >= 1) job->host = ReadNapiString(env, args[0]);
  if (argc >= 2) napi_get_value_int32(env, args[1], &job->port);
  if (argc >= 3) job->username = ReadNapiString(env, args[2]);
  if (argc >= 4) job->password = ReadNapiString(env, args[3]);
  if (argc >= 5) job->remoteBundlePath = ReadNapiString(env, args[4]);
  if (argc >= 6) {
    bool isAb = false;
    bool isTyped = false;
    napi_is_arraybuffer(env, args[5], &isAb);
    napi_is_typedarray(env, args[5], &isTyped);
    if (isAb) {
      void* ptr = nullptr;
      size_t len = 0;
      if (napi_get_arraybuffer_info(env, args[5], &ptr, &len) == napi_ok && ptr && len > 0) {
        job->bundleBytes.assign(static_cast<uint8_t*>(ptr), static_cast<uint8_t*>(ptr) + len);
      }
    } else if (isTyped) {
      napi_typedarray_type type;
      size_t len = 0;
      void* ptr = nullptr;
      if (napi_get_typedarray_info(env, args[5], &type, &len, &ptr, nullptr, nullptr) == napi_ok &&
          ptr && len > 0 && (type == napi_uint8_array || type == napi_uint8_clamped_array || type == napi_int8_array)) {
        job->bundleBytes.assign(static_cast<uint8_t*>(ptr), static_cast<uint8_t*>(ptr) + len);
      }
    }
  }
  if (argc >= 7) job->command = ReadNapiString(env, args[6]);
  if (argc >= 8) {
    napi_valuetype cbType = napi_undefined;
    napi_typeof(env, args[7], &cbType);
    if (cbType == napi_function) {
      napi_value tsName = nullptr;
      napi_create_string_utf8(env, "QtubeSshLog", NAPI_AUTO_LENGTH, &tsName);
      napi_create_threadsafe_function(env, args[7], nullptr, tsName, 0, 1, nullptr, nullptr, nullptr, CallJsLogLine, &job->logTsfn);
    }
  }
  if (argc >= 9) job->expectedHostKeySha256 = ReadNapiString(env, args[8]);
  if (job->port <= 0 || job->port > 65535) job->port = 22;

  napi_value promise = nullptr;
  napi_create_promise(env, &job->deferred, &promise);
  napi_value resourceName = nullptr;
  napi_create_string_utf8(env, "QtubeSshExec", NAPI_AUTO_LENGTH, &resourceName);
  if (napi_create_async_work(env, nullptr, resourceName, ExecuteExecJob, CompleteExecJob, job, &job->work) != napi_ok ||
      napi_queue_async_work(env, job->work) != napi_ok) {
    WipeString(job->password);
    std::vector<uint8_t>().swap(job->bundleBytes);
    if (job->logTsfn) {
      napi_release_threadsafe_function(job->logTsfn, napi_tsfn_release);
      job->logTsfn = nullptr;
    }
    if (job->work) napi_delete_async_work(env, job->work);
    napi_value result = nullptr;
    napi_create_object(env, &result);
    SetPropBool(env, result, "ok", false);
    SetPropInt32(env, result, "exitCode", -1);
    SetPropString(env, result, "hostKeySha256", "");
    SetPropString(env, result, "stdout", "");
    SetPropString(env, result, "stderr", "");
    SetPropString(env, result, "error", "无法调度 SSH 部署异步任务");
    napi_resolve_deferred(env, job->deferred, result);
    delete job;
  }
  return promise;
}

napi_value InitModule(napi_env env, napi_value exports) {
  OH_LOG_INFO(LOG_APP, "Initialized libqtube_ssh (libssh2 %{public}s)", LIBSSH2_VERSION);
  napi_property_descriptor props[] = {
      {"testConnection", nullptr, NapiTestConnection, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"uploadAndExec", nullptr, NapiUploadAndExec, nullptr, nullptr, nullptr, napi_default, nullptr},
  };
  napi_define_properties(env, exports, sizeof(props) / sizeof(props[0]), props);
  return exports;
}

napi_module g_sshModule = {
    1,
    0,
    nullptr,
    InitModule,
    "qtube_ssh",
    nullptr,
    {0},
};

}  // namespace

extern "C" __attribute__((constructor)) void RegisterQtubeSshModule(void) {
  napi_module_register(&g_sshModule);
}
