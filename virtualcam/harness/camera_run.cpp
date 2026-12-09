#include "harness_support.h"

#include "localcamera/camera_ids.h"

#include <mfapi.h>
#include <mfreadwrite.h>
#include <mfvirtualcamera.h>

#include <cwchar>

namespace localcamera::harness {

bool VerifyRegisteredActivation() {
  ComPtr<IMFActivate> activate;
  HRESULT hr = CoCreateInstance(CLSID_LocalCameraMediaSource, nullptr,
                                CLSCTX_INPROC_SERVER,
                                IID_PPV_ARGS(activate.put()));
  if (!Check(hr, L"CoCreateInstance(IMFActivate)")) {
    return false;
  }

  ComPtr<IMFAttributes> attributes;
  if (!Check(activate->QueryInterface(IID_PPV_ARGS(attributes.put())),
             L"QueryInterface IMFAttributes")) {
    return false;
  }
  UINT32 provideAssociatedSources = 0;
  hr = attributes->GetUINT32(
      MF_VIRTUALCAMERA_PROVIDE_ASSOCIATED_CAMERA_SOURCES,
      &provideAssociatedSources);
  if (!Check(hr, L"read associated-camera-source activation attribute") ||
      provideAssociatedSources != TRUE) {
    std::fwprintf(stderr, L"FAIL associated-camera-source attribute was not enabled\n");
    return false;
  }

  ComPtr<IMFMediaSourceEx> source;
  hr = activate->ActivateObject(IID_PPV_ARGS(source.put()));
  if (!Check(hr, L"IMFActivate::ActivateObject(IMFMediaSourceEx)")) {
    return false;
  }
  ComPtr<IMFSampleAllocatorControl> allocatorControl;
  if (!Check(source->QueryInterface(IID_PPV_ARGS(allocatorControl.put())),
             L"QueryInterface IMFSampleAllocatorControl")) {
    activate->ShutdownObject();
    return false;
  }
  ComPtr<IMFPresentationDescriptor> descriptor;
  hr = source->CreatePresentationDescriptor(descriptor.put());
  DWORD streamCount = 0;
  if (SUCCEEDED(hr)) {
    hr = descriptor->GetStreamDescriptorCount(&streamCount);
  }
  if (!Check(hr, L"create one-stream presentation descriptor") ||
      streamCount != 1) {
    activate->ShutdownObject();
    return false;
  }

  const HRESULT shutdownHr = activate->ShutdownObject();
  const HRESULT detachHr = activate->DetachObject();
  if (!Check(shutdownHr, L"IMFActivate::ShutdownObject") ||
      !Check(detachHr, L"IMFActivate::DetachObject")) {
    return false;
  }
  return true;
}

int RunCameraTest() {
  if (!VerifyRegisteredActivation()) {
    return 1;
  }

  ComPtr<IMFVirtualCamera> camera;
  ComPtr<IMFMediaSource> source;
  ComPtr<IMFSourceReader> reader;
  WCHAR* symbolicLink = nullptr;
  bool cameraStarted = false;
  bool passed = false;

  HRESULT hr = MFCreateVirtualCamera(
      MFVirtualCameraType_SoftwareCameraSource, MFVirtualCameraLifetime_System,
      MFVirtualCameraAccess_CurrentUser, kFriendlyName, kSourceId, nullptr, 0,
      camera.put());
  if (!Check(hr, L"MFCreateVirtualCamera(S1 parameters)")) {
    goto cleanup;
  }
  hr = camera->Start(nullptr);
  if (!Check(hr, L"IMFVirtualCamera::Start")) {
    goto cleanup;
  }
  cameraStarted = true;

  {
    UINT32 length = 0;
    hr = camera->GetAllocatedString(
        MF_DEVSOURCE_ATTRIBUTE_SOURCE_TYPE_VIDCAP_SYMBOLIC_LINK, &symbolicLink,
        &length);
  }
  if (!Check(hr, L"read virtual-camera symbolic link")) {
    goto cleanup;
  }
  std::wprintf(L"Camera symbolic link: %s\n", symbolicLink);
  if (!EnumerateCamera(symbolicLink, true)) {
    goto cleanup;
  }

  {
    ComPtr<IMFAttributes> sourceAttributes;
    hr = MFCreateAttributes(sourceAttributes.put(), 2);
    if (SUCCEEDED(hr)) {
      hr = sourceAttributes->SetGUID(MF_DEVSOURCE_ATTRIBUTE_SOURCE_TYPE,
                                     MF_DEVSOURCE_ATTRIBUTE_SOURCE_TYPE_VIDCAP_GUID);
    }
    if (SUCCEEDED(hr)) {
      hr = sourceAttributes->SetString(
          MF_DEVSOURCE_ATTRIBUTE_SOURCE_TYPE_VIDCAP_SYMBOLIC_LINK, symbolicLink);
    }
    if (SUCCEEDED(hr)) {
      hr = MFCreateDeviceSource(sourceAttributes.get(), source.put());
    }
  }
  if (!Check(hr, L"MFCreateDeviceSource through camera device link")) {
    goto cleanup;
  }

  {
    ComPtr<IMFMediaSourceEx> sourceEx;
    ComPtr<IMFGetService> getService;
    ComPtr<IKsControl> ksControl;
    if (!Check(source->QueryInterface(IID_PPV_ARGS(sourceEx.put())),
               L"QueryInterface IMFMediaSourceEx") ||
        !Check(source->QueryInterface(IID_PPV_ARGS(getService.put())),
               L"QueryInterface IMFGetService") ||
        !Check(source->QueryInterface(IID_PPV_ARGS(ksControl.put())),
               L"QueryInterface IKsControl")) {
      goto cleanup;
    }
  }

  hr = MFCreateSourceReaderFromMediaSource(source.get(), nullptr, reader.put());
  if (!Check(hr, L"MFCreateSourceReaderFromMediaSource")) {
    goto cleanup;
  }

  {
    ComPtr<IMFMediaType> mediaType;
    hr = reader->GetCurrentMediaType(kVideoStreamIndex, mediaType.put());
    if (!Check(hr, L"read negotiated camera media type")) {
      goto cleanup;
    }
    unsigned int readCount = 0;
    LONGLONG previousTimestamp = -1;
    for (unsigned int attempt = 0; attempt < 15 && readCount < kFramesToRead;
         ++attempt) {
      DWORD actualStream = 0;
      DWORD flags = 0;
      LONGLONG timestamp = 0;
      ComPtr<IMFSample> sample;
      hr = reader->ReadSample(kVideoStreamIndex, 0, &actualStream, &flags,
                              &timestamp, sample.put());
      if (FAILED(hr)) {
        Check(hr, L"IMFSourceReader::ReadSample");
        goto cleanup;
      }
      if ((flags & (MF_SOURCE_READERF_ERROR | MF_SOURCE_READERF_ENDOFSTREAM)) !=
          0) {
        std::fwprintf(stderr, L"FAIL source reader flags: 0x%08X\n", flags);
        goto cleanup;
      }
      if (!sample) {
        continue;
      }
      if (actualStream != kVideoStreamIndex ||
          (previousTimestamp >= 0 && timestamp <= previousTimestamp)) {
        std::fwprintf(stderr, L"FAIL stream index or timestamp order\n");
        goto cleanup;
      }
      if (!ValidateFrame(sample.get(), mediaType.get(), readCount + 1)) {
        goto cleanup;
      }
      previousTimestamp = timestamp;
      ++readCount;
    }
    if (readCount != kFramesToRead) {
      std::fwprintf(stderr, L"FAIL received %u/%u frames\n", readCount,
                    kFramesToRead);
      goto cleanup;
    }
  }

  std::wprintf(L"Keeping camera active briefly for FrameServer evidence capture.\n");
  Sleep(2500);
  passed = true;

cleanup:
  reader.reset();
  if (source) {
    const HRESULT sourceShutdown = source->Shutdown();
    PrintHresult(L"IMFMediaSource::Shutdown", sourceShutdown);
    source.reset();
  }
  if (camera) {
    if (cameraStarted) {
      const HRESULT stopHr = camera->Stop();
      PrintHresult(L"IMFVirtualCamera::Stop", stopHr);
      passed = passed && SUCCEEDED(stopHr);
    }
    const HRESULT removeHr = camera->Remove();
    PrintHresult(L"IMFVirtualCamera::Remove", removeHr);
    if (SUCCEEDED(removeHr)) {
      const HRESULT shutdownHr = camera->Shutdown();
      PrintHresult(L"IMFVirtualCamera::Shutdown", shutdownHr);
      passed = passed && SUCCEEDED(shutdownHr);
    } else {
      passed = false;
    }
    camera.reset();
  }
  CoTaskMemFree(symbolicLink);
  return passed ? 0 : 1;
}

}  // namespace localcamera::harness
