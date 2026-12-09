#pragma once

#include <cstddef>
#include <cstdint>
#include <vector>

namespace localcamera {

// Placeholder NV12 pre-renderizado (sem texto: so formas simples, ver decisao
// em F4-T03; nenhum literal de UI no binario). Buffer = w*h*3/2 bytes com
// plano Y (w*h) seguido do plano UV intercalado (w*h/2).
std::vector<std::uint8_t> MakePlaceholderNv12(std::uint32_t w, std::uint32_t h);

// Copia um quadro NV12 compacto (stride = w) para um buffer com `stride`.
// Retorna false se os tamanhos/strides forem incompativeis.
bool CopyNv12ToStrided(const std::uint8_t* src, std::uint32_t w,
                       std::uint32_t h, std::uint8_t* dst,
                       std::size_t dstSize, std::uint32_t stride) noexcept;

}  // namespace localcamera
