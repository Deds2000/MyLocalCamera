#include "localcamera/pipe_client.h"

#include <windows.h>
#include <aclapi.h>
#include <sddl.h>

#include <algorithm>
#include <utility>

#include "localcamera/clock.h"
#include "localcamera/peer_check.h"

namespace localcamera {

PipeClient::PipeClient(std::wstring pipeName, LatestFrameSlot& slot,
                       PipeClientOptions options)
    : name_(std::move(pipeName)), slot_(slot), options_(options) {
  stopEvent_ = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  readEvent_ = CreateEventW(nullptr, TRUE, FALSE, nullptr);
}

PipeClient::~PipeClient() {
  Stop();
  if (stopEvent_ != nullptr) CloseHandle(stopEvent_);
  if (readEvent_ != nullptr) CloseHandle(readEvent_);
}

bool PipeClient::Start() noexcept {
  if (thread_.joinable()) {
    return true;
  }
  if (stopEvent_ == nullptr || readEvent_ == nullptr) {
    return false;
  }
  ResetEvent(stopEvent_);
  try {
    thread_ = std::thread([this] { Run(); });
  } catch (...) {  // system_error nao pode cruzar a fronteira COM
    return false;
  }
  return true;
}

void PipeClient::Stop() {
  if (!thread_.joinable()) {
    return;
  }
  SetEvent(stopEvent_);
  thread_.join();
}

bool PipeClient::WaitStop(std::uint32_t ms) {
  return WaitForSingleObject(stopEvent_, ms) == WAIT_OBJECT_0;
}

void PipeClient::Run() {
  std::uint32_t backoff = options_.backoffMinMs;
  while (!WaitStop(0)) {
    try {  // nenhuma excecao pode derrubar o svchost
      // SQOS_IDENTIFICATION: o servidor nao pode se passar pela DLL (sem
      // impersonation); pipe local apenas (\\.\pipe\...).
      HANDLE pipe = CreateFileW(
          name_.c_str(), GENERIC_READ, 0, nullptr, OPEN_EXISTING,
          FILE_FLAG_OVERLAPPED | SECURITY_SQOS_PRESENT |
              SECURITY_IDENTIFICATION,
          nullptr);
      if (pipe == INVALID_HANDLE_VALUE) {
        if (WaitStop(backoff)) break;
        backoff = std::min(backoff * 2, options_.backoffMaxMs);
        continue;
      }
      if (!PeerAllowed(pipe)) {
        peerRejected_.fetch_add(1);
        CloseHandle(pipe);
        if (WaitStop(backoff)) break;
        backoff = std::min(backoff * 2, options_.backoffMaxMs);
        continue;
      }
      backoff = options_.backoffMinMs;
      connections_.fetch_add(1);
      try {
        Session(pipe);
      } catch (...) {
      }
      CloseHandle(pipe);
      if (WaitStop(options_.backoffMinMs)) break;
    } catch (...) {
      if (WaitStop(backoff)) break;
      backoff = std::min(backoff * 2, options_.backoffMaxMs);
    }
  }
}

namespace {

// SID (texto) do dono do objeto pipe. O processo do desktop tem a DACL
// padrao (usuario, SYSTEM, sessao de logon): o LocalService do Frame Server
// nao consegue abri-lo (M1.a/T12), mas le o dono do pipe com o READ_CONTROL
// que o GENERIC_READ ja inclui. Outra conta nao cria pipe cujo dono seja o
// usuario permitido (exigiria SeRestorePrivilege).
std::wstring PipeOwnerSid(HANDLE pipe) {
  PSID owner = nullptr;
  PSECURITY_DESCRIPTOR sd = nullptr;
  if (GetSecurityInfo(pipe, SE_KERNEL_OBJECT, OWNER_SECURITY_INFORMATION,
                      &owner, nullptr, nullptr, nullptr, &sd) != ERROR_SUCCESS) {
    return {};
  }
  std::wstring result;
  LPWSTR text = nullptr;
  if (owner != nullptr && ConvertSidToStringSidW(owner, &text)) {
    result = text;
    LocalFree(text);
  }
  LocalFree(sd);
  return result;
}

// SID (texto) do dono do processo servidor do pipe; vazio se indisponivel.
std::wstring ProcessOwnerSid(HANDLE pipe) {
  ULONG pid = 0;
  if (!GetNamedPipeServerProcessId(pipe, &pid)) return {};
  HANDLE proc = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
  if (proc == nullptr) return {};
  std::wstring result;
  HANDLE token = nullptr;
  if (OpenProcessToken(proc, TOKEN_QUERY, &token)) {
    DWORD size = 0;
    GetTokenInformation(token, TokenUser, nullptr, 0, &size);
    std::vector<std::uint8_t> buf(size);
    if (size != 0 && GetTokenInformation(token, TokenUser, buf.data(), size,
                                         &size)) {
      LPWSTR text = nullptr;
      if (ConvertSidToStringSidW(
              reinterpret_cast<TOKEN_USER*>(buf.data())->User.Sid, &text)) {
        result = text;
        LocalFree(text);
      }
    }
    CloseHandle(token);
  }
  CloseHandle(proc);
  return result;
}

// Dono do pipe primeiro; o token do processo so quando o dono nao e legivel.
std::wstring ServerSid(HANDLE pipe) {
  std::wstring owner = PipeOwnerSid(pipe);
  return owner.empty() ? ProcessOwnerSid(pipe) : owner;
}

// Valor gravado pelo instalador (F4-T06); vazio se ausente.
std::wstring AllowedSid() {
  wchar_t value[256];
  DWORD bytes = sizeof(value);
  if (RegGetValueW(HKEY_LOCAL_MACHINE, L"SOFTWARE\\LocalCamera",
                   L"AllowedUserSid", RRF_RT_REG_SZ | RRF_SUBKEY_WOW6464KEY,
                   nullptr, value, &bytes) != ERROR_SUCCESS) {
    return {};
  }
  return value;
}

}  // namespace

bool PipeClient::PeerAllowed(void* pipe) {
  switch (EvaluatePeer(AllowedSid(), ServerSid(static_cast<HANDLE>(pipe)))) {
    case PeerVerdict::Accept:
      return true;
    case PeerVerdict::AcceptUnverified:
      unverified_.fetch_add(1);
      return true;
    default:
      return false;
  }
}

void PipeClient::Session(void* pipe) {
  std::uint8_t header[kFrameHeaderBytes];
  SteadyClock clock;
  while (true) {
    // Sem quadros e legitimo: espera o 1o byte sem prazo (so Stop acorda);
    // dai em diante cabecalho + payload dividem um unico prazo absoluto.
    Deadline deadline;
    ReadResult r = ReadExact(pipe, header, sizeof(header), deadline);
    if (r != ReadResult::Ok) {
      return;
    }
    FrameHeader parsed;
    if (ParseFrameHeader(header, sizeof(header), &parsed) != HeaderStatus::Ok) {
      rejected_.fetch_add(1);
      return;  // dado invalido: fecha e reconecta depois
    }
    const std::size_t payload = Nv12PayloadBytes(parsed.w, parsed.h);
    if (payload > kMaxPayloadBytes) {  // defesa extra; ja garantido acima
      rejected_.fetch_add(1);
      return;
    }
    staging_.resize(payload);
    std::size_t prev = maxStaging_.load();
    while (staging_.capacity() > prev &&
           !maxStaging_.compare_exchange_weak(prev, staging_.capacity())) {
    }
    r = ReadExact(pipe, staging_.data(), payload, deadline);
    if (r != ReadResult::Ok) {
      if (r != ReadResult::Stopped) rejected_.fetch_add(1);
      return;  // truncado/lento: descarta o quadro parcial
    }
    slot_.Publish(parsed, clock.NowUs(), staging_);
    accepted_.fetch_add(1);
  }
}

PipeClient::ReadResult PipeClient::ReadExact(void* pipe, std::uint8_t* buffer,
                                             std::size_t length,
                                             Deadline& deadline) {
  HANDLE h = static_cast<HANDLE>(pipe);
  std::size_t got = 0;
  while (got < length) {
    OVERLAPPED ov{};
    ov.hEvent = static_cast<HANDLE>(readEvent_);
    ResetEvent(ov.hEvent);
    const DWORD chunk = static_cast<DWORD>(
        std::min<std::size_t>(length - got, 1u << 20));
    DWORD bytes = 0;
    if (!ReadFile(h, buffer + got, chunk, nullptr, &ov)) {
      if (GetLastError() != ERROR_IO_PENDING) {
        return ReadResult::Closed;
      }
      DWORD timeout = INFINITE;
      if (deadline.armed) {
        const std::uint64_t now = GetTickCount64();
        timeout = now >= deadline.atMs
                      ? 0
                      : static_cast<DWORD>(deadline.atMs - now);
      }
      HANDLE waits[2] = {ov.hEvent, static_cast<HANDLE>(stopEvent_)};
      const DWORD w = WaitForMultipleObjects(2, waits, FALSE, timeout);
      if (w != WAIT_OBJECT_0) {
        CancelIoEx(h, &ov);
        GetOverlappedResult(h, &ov, &bytes, TRUE);
        return w == WAIT_OBJECT_0 + 1 ? ReadResult::Stopped
                                      : ReadResult::Timeout;
      }
    }
    if (!GetOverlappedResult(h, &ov, &bytes, FALSE) || bytes == 0) {
      return ReadResult::Closed;
    }
    if (!deadline.armed) {
      deadline.armed = true;
      deadline.atMs = GetTickCount64() + options_.partialReadTimeoutMs;
    }
    got += bytes;
  }
  return ReadResult::Ok;
}

}  // namespace localcamera
