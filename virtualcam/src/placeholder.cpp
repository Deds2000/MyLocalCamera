#include "localcamera/placeholder.h"

#include <cstring>

namespace localcamera {
namespace {

struct Yuv {
  std::uint8_t y, u, v;
};

// Logotipo simples sem texto: corpo de camera claro com lente circular
// azulada sobre fundo escuro. Coordenadas relativas ao centro, em unidades
// de h/100 para escalar com qualquer resolucao.
Yuv ColorAt(std::int64_t x, std::int64_t y, std::int64_t w, std::int64_t h) {
  const std::int64_t u = h / 100;
  const std::int64_t dx = x - w / 2;
  const std::int64_t dy = y - h / 2;
  const std::int64_t r2 = dx * dx + dy * dy;
  if (r2 <= (14 * u) * (14 * u) && r2 > (11 * u) * (11 * u)) {
    return {235, 128, 128};  // anel branco da lente
  }
  if (r2 <= (11 * u) * (11 * u)) {
    return {70, 170, 100};  // vidro da lente (azul)
  }
  if (dx >= -30 * u && dx <= 30 * u && dy >= -20 * u && dy <= 20 * u) {
    return {150, 128, 128};  // corpo da camera
  }
  if (dx >= -12 * u && dx <= 12 * u && dy >= -26 * u && dy < -20 * u) {
    return {150, 128, 128};  // visor
  }
  return {24, 128, 128};  // fundo
}

}  // namespace

std::vector<std::uint8_t> MakePlaceholderNv12(std::uint32_t w,
                                              std::uint32_t h) {
  std::vector<std::uint8_t> out;
  if (w == 0 || h == 0 || (w % 2) != 0 || (h % 2) != 0) {
    return out;
  }
  const std::size_t luma = static_cast<std::size_t>(w) * h;
  out.resize(luma + luma / 2);
  for (std::uint32_t y = 0; y < h; ++y) {
    for (std::uint32_t x = 0; x < w; ++x) {
      out[static_cast<std::size_t>(y) * w + x] = ColorAt(x, y, w, h).y;
    }
  }
  std::uint8_t* uv = out.data() + luma;
  for (std::uint32_t y = 0; y < h / 2; ++y) {
    for (std::uint32_t x = 0; x < w / 2; ++x) {
      const Yuv c = ColorAt(2 * x + 1, 2 * y + 1, w, h);
      uv[static_cast<std::size_t>(y) * w + 2 * x] = c.u;
      uv[static_cast<std::size_t>(y) * w + 2 * x + 1] = c.v;
    }
  }
  return out;
}

bool CopyNv12ToStrided(const std::uint8_t* src, std::uint32_t w,
                       std::uint32_t h, std::uint8_t* dst,
                       std::size_t dstSize, std::uint32_t stride) noexcept {
  if (src == nullptr || dst == nullptr || stride < w || (w % 2) != 0 ||
      (h % 2) != 0) {
    return false;
  }
  const std::size_t dstLuma = static_cast<std::size_t>(stride) * h;
  if (dstSize < dstLuma + dstLuma / 2) {
    return false;
  }
  for (std::uint32_t y = 0; y < h; ++y) {
    std::memcpy(dst + static_cast<std::size_t>(y) * stride,
                src + static_cast<std::size_t>(y) * w, w);
  }
  const std::uint8_t* srcUv = src + static_cast<std::size_t>(w) * h;
  std::uint8_t* dstUv = dst + dstLuma;
  for (std::uint32_t y = 0; y < h / 2; ++y) {
    std::memcpy(dstUv + static_cast<std::size_t>(y) * stride,
                srcUv + static_cast<std::size_t>(y) * w, w);
  }
  return true;
}

}  // namespace localcamera
