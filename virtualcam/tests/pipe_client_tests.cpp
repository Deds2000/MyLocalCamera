// Reconexao com named pipe REAL criado pelo proprio teste (servidor em thread).
// Sequencia: sessao 1 valida -> sessao 2 cabecalho hostil -> sessao 3 payload
// truncado -> sessao 4 valida. O cliente deve reconectar em todas. Prazo duro:
// 10 s (watchdog encerra o processo).
#include <windows.h>

#include <atomic>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <string>
#include <thread>
#include <vector>

#include "localcamera/frame_channel.h"
#include "localcamera/frame_slot.h"
#include "localcamera/pipe_client.h"
#include "test_support.h"

using namespace localcamera;

namespace {

constexpr std::uint32_t kW = 64, kH = 48;

// Cria o pipe, espera o cliente (ate 5 s) e escreve `bytes`; fecha o handle.
bool ServeOnce(const std::wstring& name, const std::vector<std::uint8_t>& bytes) {
  HANDLE pipe = CreateNamedPipeW(
      name.c_str(), PIPE_ACCESS_OUTBOUND | FILE_FLAG_OVERLAPPED,
      PIPE_TYPE_BYTE | PIPE_WAIT | PIPE_REJECT_REMOTE_CLIENTS, 1, 1 << 20,
      1 << 20, 0, nullptr);
  if (pipe == INVALID_HANDLE_VALUE) return false;
  HANDLE ev = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  OVERLAPPED ov{};
  ov.hEvent = ev;
  bool connected = false;
  if (!ConnectNamedPipe(pipe, &ov)) {
    const DWORD err = GetLastError();
    if (err == ERROR_PIPE_CONNECTED) {
      connected = true;
    } else if (err == ERROR_IO_PENDING) {
      connected = WaitForSingleObject(ev, 5000) == WAIT_OBJECT_0;
      if (!connected) CancelIoEx(pipe, &ov);
    }
  } else {
    connected = true;
  }
  bool wrote = false;
  if (connected) {
    OVERLAPPED wov{};
    wov.hEvent = ev;
    ResetEvent(ev);
    DWORD n = 0;
    if (!WriteFile(pipe, bytes.data(), static_cast<DWORD>(bytes.size()),
                   nullptr, &wov) &&
        GetLastError() == ERROR_IO_PENDING) {
      WaitForSingleObject(ev, 5000);
    }
    wrote = GetOverlappedResult(pipe, &wov, &n, FALSE) && n == bytes.size();
  }
  CloseHandle(pipe);  // o cliente ainda le o que ja esta no buffer
  CloseHandle(ev);
  return wrote;
}

std::vector<std::uint8_t> Message(const FrameHeader& h, std::size_t payload,
                                  std::uint8_t fill) {
  std::vector<std::uint8_t> m(kFrameHeaderBytes + payload, fill);
  EncodeFrameHeader(h, m.data());
  return m;
}

// Flag compartilhada entre threads (servidor e principal).
struct Flag {
  std::atomic<bool> v{true};
  Flag& operator&=(bool b) {
    if (!b) v = false;
    return *this;
  }
};

}  // namespace

int main() {
  // Watchdog duro de 10 s: encerra o processo se algo travar.
  std::atomic<bool> done{false};
  std::thread watchdog([&] {
    for (int i = 0; i < 100 && !done; ++i) {
      std::this_thread::sleep_for(std::chrono::milliseconds(100));
    }
    if (!done) {
      std::fputs("TIMEOUT: teste de pipe excedeu 10 s\n", stderr);
      std::_Exit(3);
    }
  });

  const std::wstring name =
      L"\\\\.\\pipe\\LocalCameraTest-" + std::to_wstring(GetCurrentProcessId());
  const std::size_t payload = Nv12PayloadBytes(kW, kH);
  Flag ok;
  LatestFrameSlot slot;
  PipeClientOptions opt;
  opt.backoffMinMs = 10;
  opt.backoffMaxMs = 50;
  opt.partialReadTimeoutMs = 300;
  PipeClient client(name, slot, opt);

  // Servidor so sobe depois do Start: pipe ausente nao pode travar o cliente.
  client.Start();

  std::thread server([&] {
    ok &= Expect(ServeOnce(name, Message({kW, kH, kFormatNv12, 1, 10},
                                         payload, 0xAB)),
                 "servidor: sessao 1");
    // hostil: dimensoes gigantes, sem payload (nada deve ser alocado)
    FrameHeader hostile{0xFFFFFFFEu, 0xFFFFFFFEu, kFormatNv12, 2, 0};
    ok &= Expect(ServeOnce(name, Message(hostile, 0, 0)), "servidor: sessao 2");
    // truncado: cabecalho valido e so metade do payload
    ok &= Expect(ServeOnce(name, Message({kW, kH, kFormatNv12, 3, 0},
                                         payload / 2, 0xCD)),
                 "servidor: sessao 3");
    ok &= Expect(ServeOnce(name, Message({kW, kH, kFormatNv12, 4, 20},
                                         payload, 0xEF)),
                 "servidor: sessao 4");
  });

  Frame f;
  ok &= Expect(slot.WaitForGenerationAfter(0, 6000), "quadro 1 chegou");
  ok &= Expect(slot.TakeIfNew(f) && f.header.seq == 1 &&
                   f.data.size() == payload && f.data[0] == 0xAB,
               "quadro 1 integro");
  // Os quadros hostil/truncado nao podem ser publicados; o proximo e o 4.
  ok &= Expect(slot.WaitForGenerationAfter(1, 6000), "quadro 4 chegou");
  ok &= Expect(slot.TakeIfNew(f) && f.header.seq == 4 && f.data[0] == 0xEF,
               "quadro 4 integro apos reconexoes");
  ok &= Expect(slot.Generation() == 2, "so 2 quadros validos publicados");
  server.join();
  ok &= Expect(client.Connections() >= 4, "cliente reconectou 4 vezes");
  ok &= Expect(client.Rejected() >= 2, "hostil e truncado rejeitados");
  ok &= Expect(client.MaxStagingBytes() <= kMaxPayloadBytes,
               "memoria do cliente limitada ao maximo validado");
  client.Stop();
  done = true;
  watchdog.join();
  return ok.v ? 0 : 1;
}
