#pragma once

#include <cstddef>
#include <cstdint>

namespace localcamera {

inline constexpr std::uint32_t kFrameWidth = 1920;
inline constexpr std::uint32_t kFrameHeight = 1080;
inline constexpr std::uint32_t kFrameRate = 30;
inline constexpr std::size_t kLumaBytes =
    static_cast<std::size_t>(kFrameWidth) * kFrameHeight;
inline constexpr std::size_t kFrameBytes = kLumaBytes + kLumaBytes / 2;
inline constexpr std::int64_t kFrameDuration100ns = 10'000'000 / kFrameRate;

// S1's synthetic source is a blue vertical gradient with a scan line moving
// down one row per second. The same pattern is deterministic for a frame index.
bool FillNv12Pattern(std::uint8_t* output, std::size_t outputSize,
                     std::uint64_t frameIndex) noexcept;
bool FillNv12PatternWithStride(std::uint8_t* output, std::size_t outputSize,
                               std::uint32_t stride,
                               std::uint64_t frameIndex) noexcept;

}  // namespace localcamera
