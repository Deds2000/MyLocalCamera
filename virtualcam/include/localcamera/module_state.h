#pragma once

#include <atomic>

namespace localcamera {

inline std::atomic<long> g_liveObjects{0};
inline std::atomic<long> g_serverLocks{0};

}  // namespace localcamera
