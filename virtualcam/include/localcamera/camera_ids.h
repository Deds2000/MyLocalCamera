#pragma once

#include <guiddef.h>

inline constexpr GUID CLSID_LocalCameraMediaSource{
    0xb9f21301,
    0xdf91,
    0x4f89,
    {0xaa, 0x49, 0x94, 0x48, 0x4f, 0x37, 0x21, 0x8e},
};

inline constexpr wchar_t LocalCameraFriendlyName[] = L"LocalCamera";
