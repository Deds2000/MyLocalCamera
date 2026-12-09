#include "localcamera/frame_pattern.h"

namespace localcamera {

bool FillNv12Pattern(std::uint8_t* output, std::size_t outputSize,
                     std::uint64_t frameIndex) noexcept {
  if (output == nullptr || outputSize != kFrameBytes) {
    return false;
  }
  return FillNv12PatternWithStride(output, outputSize, kFrameWidth, frameIndex);
}

bool FillNv12PatternWithStride(std::uint8_t* output, std::size_t outputSize,
                               std::uint32_t stride,
                               std::uint64_t frameIndex) noexcept {
  if (output == nullptr || stride < kFrameWidth || (stride % 2) != 0) {
    return false;
  }
  const auto lumaBytes = static_cast<std::size_t>(stride) * kFrameHeight;
  const auto requiredBytes = lumaBytes + lumaBytes / 2;
  if (outputSize < requiredBytes) {
    return false;
  }

  const auto scanLine =
      static_cast<std::uint32_t>((frameIndex / kFrameRate) % kFrameHeight);
  for (std::uint32_t y = 0; y < kFrameHeight; ++y) {
    const auto gradient =
        static_cast<std::uint8_t>(16 + (219ULL * y) / (kFrameHeight - 1));
    const auto luma =
        y == scanLine ? static_cast<std::uint8_t>(235) : gradient;
    auto* row = output + static_cast<std::size_t>(y) * stride;
    for (std::uint32_t x = 0; x < kFrameWidth; ++x) {
      row[x] = luma;
    }
  }

  auto* chroma = output + lumaBytes;
  for (std::uint32_t y = 0; y < kFrameHeight / 2; ++y) {
    auto* row = chroma + static_cast<std::size_t>(y) * stride;
    for (std::uint32_t x = 0; x < kFrameWidth; x += 2) {
      row[x] = 240;      // U: blue tint
      row[x + 1] = 110;  // V
    }
  }
  return true;
}

}  // namespace localcamera
