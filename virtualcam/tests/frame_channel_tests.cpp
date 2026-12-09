// UT-4.01 e ST-4.04: validacao pura do cabecalho do canal (sem pipe).
#include <cstdint>
#include <cstring>

#include "localcamera/frame_channel.h"
#include "test_support.h"

using namespace localcamera;

namespace {

HeaderStatus Parse(const FrameHeader& h, std::size_t len = kFrameHeaderBytes) {
  std::uint8_t buf[kFrameHeaderBytes];
  EncodeFrameHeader(h, buf);
  FrameHeader out;
  return ParseFrameHeader(buf, len, &out);
}

}  // namespace

int main() {
  bool ok = true;
  const FrameHeader good{1920, 1080, kFormatNv12, 7, 123456};

  // UT-4.01: valido, round-trip e little-endian fixo.
  std::uint8_t buf[kFrameHeaderBytes];
  EncodeFrameHeader(good, buf);
  ok &= Expect(buf[0] == 0x80 && buf[1] == 0x07 && buf[2] == 0 && buf[3] == 0,
               "w deve ser little-endian (1920 = 80 07 00 00)");
  ok &= Expect(buf[8] == 1 && buf[12] == 7, "format/seq em offsets 8 e 12");
  FrameHeader out;
  ok &= Expect(ParseFrameHeader(buf, sizeof(buf), &out) == HeaderStatus::Ok &&
                   out.w == 1920 && out.h == 1080 && out.format == 1 &&
                   out.seq == 7 && out.ptsUs == 123456,
               "cabecalho valido deve ser aceito e coincidir");
  ok &= Expect(Nv12PayloadBytes(1920, 1080) == 3'110'400, "payload 1080p");
  ok &= Expect(kFrameHeaderBytes == 28, "cabecalho tem 28 bytes");

  // Truncado: ignorar (esperar mais dados), nunca ler alem do buffer.
  for (std::size_t n = 0; n < kFrameHeaderBytes; ++n) {
    ok &= Expect(ParseFrameHeader(buf, n, &out) == HeaderStatus::Truncated,
                 "cabecalho truncado deve ser Truncated");
  }
  ok &= Expect(ParseFrameHeader(nullptr, 28, &out) == HeaderStatus::Truncated,
               "ponteiro nulo nao pode causar crash");

  // Formato desconhecido: fechar.
  for (std::uint32_t f : {0u, 2u, 3u, 0xFFFFFFFFu}) {
    FrameHeader h = good;
    h.format = f;
    ok &= Expect(Parse(h) == HeaderStatus::BadFormat, "format desconhecido");
  }

  // Limites de dimensao (UT-4.01 / ST-4.04): nada de alocar antes de validar.
  struct Case { std::uint32_t w, h; HeaderStatus expected; };
  const Case cases[] = {
      {16, 16, HeaderStatus::Ok},
      {3840, 2160, HeaderStatus::Ok},
      {1921, 1080, HeaderStatus::BadDimensions},
      {1920, 1081, HeaderStatus::BadDimensions},
      {14, 16, HeaderStatus::BadDimensions},
      {16, 0, HeaderStatus::BadDimensions},
      {0, 0, HeaderStatus::BadDimensions},
      {3842, 2160, HeaderStatus::BadDimensions},
      {3840, 2162, HeaderStatus::BadDimensions},
      {0xFFFFFFFEu, 0xFFFFFFFEu, HeaderStatus::BadDimensions},
      {0x80000000u, 2, HeaderStatus::BadDimensions},
      {65536, 65536, HeaderStatus::BadDimensions},
  };
  for (const Case& c : cases) {
    FrameHeader h = good;
    h.w = c.w;
    h.h = c.h;
    ok &= Expect(Parse(h) == c.expected, "dimensao em caso-limite");
  }

  // ST-4.04: todo cabecalho aceito implica payload <= limite maximo fixo.
  bool bounded = true;
  const std::uint32_t samples[] = {0u, 1u, 2u, 15u, 16u, 1920u, 3840u, 3842u,
                                   65534u, 0x7FFFFFFEu, 0xFFFFFFFEu};
  for (std::uint32_t w : samples) {
    for (std::uint32_t hh : samples) {
      FrameHeader h = good;
      h.w = w;
      h.h = hh;
      if (Parse(h) == HeaderStatus::Ok &&
          Nv12PayloadBytes(w, hh) > kMaxPayloadBytes) {
        bounded = false;
      }
    }
  }
  ok &= Expect(bounded, "payload aceito nunca excede kMaxPayloadBytes");
  ok &= Expect(kMaxPayloadBytes == 3840u * 2160u * 3u / 2u, "limite maximo");

  // Lixo aleatorio deterministico nunca causa crash.
  std::uint32_t state = 12345;
  for (int i = 0; i < 100000; ++i) {
    std::uint8_t junk[kFrameHeaderBytes];
    for (auto& b : junk) {
      state = state * 1664525u + 1013904223u;
      b = static_cast<std::uint8_t>(state >> 24);
    }
    if (ParseFrameHeader(junk, sizeof(junk), &out) == HeaderStatus::Ok) {
      ok &= Expect(Nv12PayloadBytes(out.w, out.h) <= kMaxPayloadBytes,
                   "lixo aceito excede limite");
    }
  }
  return ok ? 0 : 1;
}
