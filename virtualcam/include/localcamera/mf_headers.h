#pragma once

#include <windows.h>
#include <ole2.h>
#include <unknwn.h>
#include <mfapi.h>
#include <mferror.h>
#include <mfidl.h>
#include <mfobjects.h>
#include <ks.h>
#include <ksproxy.h>
#include <ksmedia.h>

#include <atomic>
#include <cstdint>
#include <mutex>

#include "localcamera/camera_ids.h"
#include "localcamera/frame_pattern.h"
