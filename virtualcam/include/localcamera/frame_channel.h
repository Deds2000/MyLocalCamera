#pragma once

#include <cstddef>
#include <cstdint>
#include <vector>

namespace localcamera {

// Canal de quadros app -> DLL (ADR 0003, docs/adr/0003-canal-frames-vcam.md).
// Formato identico ao do spike S2 (spikes/s2/pipe-server/src/protocol.rs):
// cada mensagem = cabecalho de 28 bytes little-endian
//   {w:u32, h:u32, format:u32 (1 = NV12), seq:u64, pts_us:u64}
// seguido de um payload NV12 de exatamente w*h*3/2 bytes.
// O pipe e criado pelo app (modo byte); a DLL e sempre o cliente.
inline constexpr wchar_t kPipeName[] = L"\\\\.\\pipe\\LocalCamera";

inline constexpr std::size_t kFrameHeaderBytes = 28;
inline constexpr std::uint32_t kFormatNv12 = 1;
inline constexpr std::uint32_t kMinChannelDim = 16;
inline constexpr std::uint32_t kMaxChannelWidth = 3840;
inline constexpr std::uint32_t kMaxChannelHeight = 2160;
inline constexpr std::size_t kMaxPayloadBytes =
    static_cast<std::size_t>(kMaxChannelWidth) * kMaxChannelHeight * 3 / 2;

struct FrameHeader {
  std::uint32_t w{};
  std::uint32_t h{};
  std::uint32_t format{};
  std::uint64_t seq{};
  std::uint64_t ptsUs{};
};

enum class HeaderStatus {
  Ok,            // cabecalho valido: ler o payload
  Truncated,     // bytes insuficientes: ignorar ate chegar mais dados
  BadFormat,     // format != NV12: fechar a conexao
  BadDimensions  // w/h impares ou fora de [16..3840]x[16..2160]: fechar
};

// Tamanho exato do payload NV12 (w*h*3/2). Use apenas com w,h validados.
constexpr std::size_t Nv12PayloadBytes(std::uint32_t w,
                                       std::uint32_t h) noexcept {
  return static_cast<std::size_t>(w) * h * 3 / 2;
}

// Funcao pura: valida o cabecalho ANTES de qualquer alocacao.
HeaderStatus ParseFrameHeader(const std::uint8_t* data, std::size_t length,
                              FrameHeader* out) noexcept;

// Serializa o cabecalho (usado por testes e emissores nativos).
void EncodeFrameHeader(const FrameHeader& header,
                       std::uint8_t out[kFrameHeaderBytes]) noexcept;

// Quadro recebido e validado.
struct Frame {
  FrameHeader header{};
  // Instante (relogio monotonico, us) em que o pipe entregou o quadro.
  std::int64_t arrivalUs{};
  std::vector<std::uint8_t> data;
};

}  // namespace localcamera
