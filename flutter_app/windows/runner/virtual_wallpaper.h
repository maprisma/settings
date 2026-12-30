#pragma once

#include <windows.h>
#include <objectarray.h>
#include <servprov.h>
#include <winstring.h>
#include <wrl/client.h>
#include <wrl/wrappers/corewrappers.h>

#include <string>
#include <utility>
#include <vector>

// Explorer's Windows 11 interfaces are versioned and not part of the SDK.
// Only use this exact pair of IIDs. Never guess a layout on another build.
namespace desktops {
using Microsoft::WRL::ComPtr;
using Microsoft::WRL::Wrappers::HString;

struct __declspec(uuid("3F07F4BE-B107-441A-AF0F-39D82529072C"))
    Desktop : IUnknown {
  virtual HRESULT STDMETHODCALLTYPE IsViewVisible(IUnknown*, BOOL*) = 0;
  virtual HRESULT STDMETHODCALLTYPE GetId(GUID*) = 0;
  virtual HRESULT STDMETHODCALLTYPE GetName(HSTRING*) = 0;
  virtual HRESULT STDMETHODCALLTYPE GetWallpaperPath(HSTRING*) = 0;
};

struct __declspec(uuid("53F5CA0B-158F-4124-900C-057158060B27"))
    Manager : IUnknown {
  virtual HRESULT STDMETHODCALLTYPE GetCount(UINT*) = 0;
  virtual HRESULT STDMETHODCALLTYPE MoveView(IUnknown*, Desktop*) = 0;
  virtual HRESULT STDMETHODCALLTYPE CanMove(IUnknown*, BOOL*) = 0;
  virtual HRESULT STDMETHODCALLTYPE Current(Desktop**) = 0;
  virtual HRESULT STDMETHODCALLTYPE GetDesktops(IObjectArray**) = 0;
  virtual HRESULT STDMETHODCALLTYPE Adjacent(Desktop*, int, Desktop**) = 0;
  virtual HRESULT STDMETHODCALLTYPE SwitchTo(Desktop*) = 0;
  // Windows 11 24H2 inserted this slot without changing the manager IID.
  virtual HRESULT STDMETHODCALLTYPE SwitchAndMove(Desktop*) = 0;
  virtual HRESULT STDMETHODCALLTYPE Create(Desktop**) = 0;
  virtual HRESULT STDMETHODCALLTYPE Move(Desktop*, UINT) = 0;
  virtual HRESULT STDMETHODCALLTYPE Remove(Desktop*, Desktop*) = 0;
  virtual HRESULT STDMETHODCALLTYPE Find(REFGUID, Desktop**) = 0;
  virtual HRESULT STDMETHODCALLTYPE GetViews(Desktop*, IObjectArray**, IObjectArray**) = 0;
  virtual HRESULT STDMETHODCALLTYPE SetName(Desktop*, HSTRING) = 0;
  virtual HRESULT STDMETHODCALLTYPE SetWallpaper(Desktop*, HSTRING) = 0;
};

struct Workspace {
  ComPtr<Desktop> desktop;
  std::string id;
  std::wstring path;
};

struct Snapshot {
  ComPtr<Manager> manager;
  std::vector<Workspace> items;

  bool Set(const Workspace& item, const std::wstring& path) const {
    HString value;
    HString actual;
    if (FAILED(value.Set(path.c_str(), static_cast<UINT32>(path.size()))) ||
        FAILED(manager->SetWallpaper(item.desktop.Get(), value.Get())) ||
        FAILED(item.desktop->GetWallpaperPath(actual.GetAddressOf()))) {
      return false;
    }
    return CompareStringOrdinal(actual.GetRawBuffer(nullptr), -1,
                                path.c_str(), -1, TRUE) == CSTR_EQUAL;
  }

  HRESULT Read() {
    constexpr GUID shellId = {0xc2f03a33, 0x21f5, 0x47fa,
        {0xb4, 0xbb, 0x15, 0x63, 0x62, 0xa2, 0xf2, 0x39}};
    constexpr GUID serviceId = {0xc5e0cdca, 0x7b6e, 0x41b2,
        {0x9f, 0xc4, 0xd9, 0x39, 0x75, 0xcc, 0x46, 0x7b}};
    ComPtr<IServiceProvider> shell;
    HRESULT hr = CoCreateInstance(shellId, nullptr, CLSCTX_LOCAL_SERVER,
                                  IID_PPV_ARGS(&shell));
    if (FAILED(hr)) return hr;
    hr = shell->QueryService(serviceId, IID_PPV_ARGS(&manager));
    if (FAILED(hr)) return hr;
    ComPtr<IObjectArray> list;
    UINT count = 0;
    if (FAILED(manager->GetDesktops(&list)) || !list ||
        FAILED(list->GetCount(&count)) || !count) return E_FAIL;
    for (UINT i = 0; i < count; ++i) {
      Workspace item;
      GUID guid{};
      wchar_t id[39]{};
      HString path;
      if (FAILED(list->GetAt(i, IID_PPV_ARGS(&item.desktop))) || !item.desktop ||
          FAILED(item.desktop->GetId(&guid)) || !StringFromGUID2(guid, id, 39) ||
          FAILED(item.desktop->GetWallpaperPath(path.GetAddressOf()))) return E_FAIL;
      for (const wchar_t* c = id; *c; ++c) item.id += static_cast<char>(*c);
      item.path = path.GetRawBuffer(nullptr);
      items.push_back(std::move(item));
    }
    return S_OK;
  }
};
}  // namespace desktops
