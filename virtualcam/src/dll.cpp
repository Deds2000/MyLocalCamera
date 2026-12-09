#include "localcamera/camera_ids.h"
#include "localcamera/media_source_activate.h"
#include "localcamera/module_state.h"

#include <new>

namespace {

class ClassFactory final : public IClassFactory {
 public:
  ClassFactory() noexcept {
    localcamera::g_liveObjects.fetch_add(1, std::memory_order_relaxed);
  }

  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID iid, void** object) override {
    if (object == nullptr) {
      return E_POINTER;
    }
    *object = nullptr;
    if (iid != IID_IUnknown && iid != IID_IClassFactory) {
      return E_NOINTERFACE;
    }
    *object = static_cast<IClassFactory*>(this);
    AddRef();
    return S_OK;
  }

  ULONG STDMETHODCALLTYPE AddRef() override {
    return references_.fetch_add(1, std::memory_order_relaxed) + 1;
  }

  ULONG STDMETHODCALLTYPE Release() override {
    const ULONG remaining =
        references_.fetch_sub(1, std::memory_order_acq_rel) - 1;
    if (remaining == 0) {
      delete this;
    }
    return remaining;
  }

  HRESULT STDMETHODCALLTYPE CreateInstance(IUnknown* outer, REFIID iid,
                                            void** object) override {
    if (outer != nullptr) {
      return CLASS_E_NOAGGREGATION;
    }
    return localcamera::CreateMediaSourceActivate(iid, object);
  }

  HRESULT STDMETHODCALLTYPE LockServer(BOOL lock) override {
    if (lock) {
      localcamera::g_serverLocks.fetch_add(1, std::memory_order_relaxed);
      return S_OK;
    }
    const long previous =
        localcamera::g_serverLocks.fetch_sub(1, std::memory_order_acq_rel);
    if (previous <= 0) {
      localcamera::g_serverLocks.fetch_add(1, std::memory_order_relaxed);
      return E_UNEXPECTED;
    }
    return S_OK;
  }

 private:
  ~ClassFactory() {
    localcamera::g_liveObjects.fetch_sub(1, std::memory_order_relaxed);
  }

  std::atomic<ULONG> references_{1};
};

}  // namespace

extern "C" HRESULT WINAPI DllGetClassObject(REFCLSID classId, REFIID iid,
                                           LPVOID* object) {
  if (object == nullptr) {
    return E_POINTER;
  }
  *object = nullptr;
  if (classId != CLSID_LocalCameraMediaSource) {
    return CLASS_E_CLASSNOTAVAILABLE;
  }

  auto* factory = new (std::nothrow) ClassFactory();
  if (factory == nullptr) {
    return E_OUTOFMEMORY;
  }
  const HRESULT hr = factory->QueryInterface(iid, object);
  factory->Release();
  return hr;
}

extern "C" HRESULT WINAPI DllCanUnloadNow() {
  return localcamera::g_liveObjects.load(std::memory_order_acquire) == 0 &&
                 localcamera::g_serverLocks.load(std::memory_order_acquire) == 0
             ? S_OK
             : S_FALSE;
}
