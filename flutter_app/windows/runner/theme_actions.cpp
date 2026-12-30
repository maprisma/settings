#include "theme_actions.h"

#include <dwmapi.h>
#include <shlobj.h>
#include <shobjidl.h>
#include <wrl/client.h>

#include <algorithm>
#include <atomic>
#include <charconv>
#include <cmath>
#include <condition_variable>
#include <cstdint>
#include <cstring>
#include <deque>
#include <filesystem>
#include <fstream>
#include <functional>
#include <map>
#include <mutex>
#include <optional>
#include <set>
#include <sstream>
#include <string>
#include <thread>
#include <vector>

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include "utils.h"
#include "virtual_wallpaper.h"

#ifndef DWMWA_USE_IMMERSIVE_DARK_MODE
#define DWMWA_USE_IMMERSIVE_DARK_MODE 20
#endif
#ifndef DWMWA_BORDER_COLOR
#define DWMWA_BORDER_COLOR 34
#endif
#ifndef DWMWA_CAPTION_COLOR
#define DWMWA_CAPTION_COLOR 35
#endif
#ifndef DWMWA_TEXT_COLOR
#define DWMWA_TEXT_COLOR 36
#endif
#ifndef DWMWA_COLOR_DEFAULT
#define DWMWA_COLOR_DEFAULT 0xFFFFFFFF
#endif

namespace {
using flutter::EncodableList;
using flutter::EncodableMap;
using flutter::EncodableValue;
using Microsoft::WRL::ComPtr;

constexpr char kChannel[] = "maprisma/settings/theme";

std::atomic<bool> g_shuttingDown{false};

const wchar_t kRegDesktop[] = L"Control Panel\\Desktop";
const wchar_t kRegPersonalize[] =
    L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize";
const wchar_t kRegDwm[] = L"Software\\Microsoft\\Windows\\DWM";
const wchar_t kRegExplorerAccent[] =
    L"Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\Accent";
const wchar_t kRegExplorerWallpapers[] =
    L"Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\Wallpapers";
const wchar_t kRegDesktopSpotlight[] =
    L"Software\\Microsoft\\Windows\\CurrentVersion\\DesktopSpotlight\\Settings";
const wchar_t kRegAccessibility[] =
    L"Software\\Microsoft\\Accessibility";

// ---------------------------------------------------------------------------
// String / hex helpers
// ---------------------------------------------------------------------------

std::wstring Utf16FromUtf8(const std::string& utf8) {
  if (utf8.empty()) return {};
  const int count = MultiByteToWideChar(
      CP_UTF8, MB_ERR_INVALID_CHARS, utf8.c_str(),
      static_cast<int>(utf8.size()), nullptr, 0);
  if (count <= 0) return {};
  std::wstring out(static_cast<size_t>(count), L'\0');
  MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, utf8.c_str(),
                      static_cast<int>(utf8.size()), out.data(), count);
  return out;
}

std::string HexEncode(const BYTE* data, size_t len) {
  static constexpr char kHex[] = "0123456789abcdef";
  std::string out;
  out.reserve(len * 2);
  for (size_t i = 0; i < len; ++i) {
    out.push_back(kHex[(data[i] >> 4) & 0x0F]);
    out.push_back(kHex[data[i] & 0x0F]);
  }
  return out;
}

std::optional<std::vector<BYTE>> HexDecode(const std::string& hex) {
  if (hex.size() % 2 != 0) return std::nullopt;
  auto nibble = [](char c) -> int {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
  };
  std::vector<BYTE> out;
  out.reserve(hex.size() / 2);
  for (size_t i = 0; i < hex.size(); i += 2) {
    int hi = nibble(hex[i]);
    int lo = nibble(hex[i + 1]);
    if (hi < 0 || lo < 0) return std::nullopt;
    out.push_back(static_cast<BYTE>((hi << 4) | lo));
  }
  return out;
}

std::optional<COLORREF> ParseHexRgb(const std::string& hex) {
  if (hex.size() != 7 || hex[0] != '#') return std::nullopt;
  auto bytes = HexDecode(hex.substr(1));
  if (!bytes || bytes->size() != 3) return std::nullopt;
  return RGB((*bytes)[0], (*bytes)[1], (*bytes)[2]);
}

std::string FormatColorRef(COLORREF c) {
  char buf[8];
  snprintf(buf, sizeof(buf), "#%02x%02x%02x", GetRValue(c), GetGValue(c),
           GetBValue(c));
  return std::string(buf);
}

std::optional<std::string> GetMapString(const EncodableMap& map,
                                        const char* key) {
  auto it = map.find(EncodableValue(key));
  if (it == map.end()) return std::nullopt;
  if (const auto* s = std::get_if<std::string>(&it->second)) {
    return *s;
  }
  return std::nullopt;
}

std::optional<int> GetMapInt(const EncodableMap& map, const char* key) {
  auto it = map.find(EncodableValue(key));
  if (it == map.end()) return std::nullopt;
  if (const auto* i = std::get_if<int>(&it->second)) return *i;
  if (const auto* l = std::get_if<int64_t>(&it->second)) {
    return static_cast<int>(*l);
  }
  return std::nullopt;
}

std::optional<bool> GetMapBool(const EncodableMap& map, const char* key) {
  auto it = map.find(EncodableValue(key));
  if (it == map.end()) return std::nullopt;
  if (const auto* b = std::get_if<bool>(&it->second)) return *b;
  return std::nullopt;
}

// ---------------------------------------------------------------------------
// OS / capability queries
// ---------------------------------------------------------------------------

DWORD WindowsBuildNumber() {
  DWORD size = 0;
  wchar_t buf[32]{};
  size = sizeof(buf);
  if (RegGetValueW(HKEY_LOCAL_MACHINE,
                   L"SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion",
                   L"CurrentBuildNumber", RRF_RT_REG_SZ, nullptr, buf,
                   &size) == ERROR_SUCCESS) {
    return static_cast<DWORD>(_wtoi(buf));
  }
  return 0;
}

bool IsHighContrastActive() {
  HIGHCONTRASTW hc{};
  hc.cbSize = sizeof(hc);
  if (SystemParametersInfoW(SPI_GETHIGHCONTRAST, sizeof(hc), &hc, 0)) {
    return (hc.dwFlags & HCF_HIGHCONTRASTON) != 0;
  }
  return false;
}

// ---------------------------------------------------------------------------
// Registry helpers
// ---------------------------------------------------------------------------

struct RegValueSnapshot {
  bool ok = false;
  bool present = false;
  DWORD type = 0;
  std::vector<BYTE> data;
};

RegValueSnapshot ReadRegValue(const wchar_t* subKey, const wchar_t* name) {
  RegValueSnapshot snap;
  HKEY key = nullptr;
  const LSTATUS openRes =
      RegOpenKeyExW(HKEY_CURRENT_USER, subKey, 0, KEY_READ, &key);
  if (openRes == ERROR_FILE_NOT_FOUND) {
    snap.ok = true;
    return snap;
  }
  if (openRes != ERROR_SUCCESS) {
    return snap;
  }
  DWORD type = 0;
  DWORD size = 0;
  LSTATUS status = RegQueryValueExW(key, name, nullptr, &type, nullptr, &size);
  if (status == ERROR_FILE_NOT_FOUND) {
    snap.ok = true;
    RegCloseKey(key);
    return snap;
  }
  if (status == ERROR_SUCCESS && size <= 1048576) {
    snap.present = true;
    snap.type = type;
    if (size == 0) {
      snap.ok = true;
    } else {
      snap.data.resize(size);
      if (RegQueryValueExW(key, name, nullptr, &type, snap.data.data(), &size) ==
          ERROR_SUCCESS) {
        snap.data.resize(size);
        snap.ok = true;
      } else {
        snap.present = false;
        snap.data.clear();
      }
    }
  }
  RegCloseKey(key);
  return snap;
}

std::optional<DWORD> ReadRegDWord(const wchar_t* subKey, const wchar_t* name) {
  DWORD value = 0;
  DWORD size = sizeof(value);
  if (RegGetValueW(HKEY_CURRENT_USER, subKey, name, RRF_RT_REG_DWORD, nullptr,
                   &value, &size) == ERROR_SUCCESS) {
    return value;
  }
  return std::nullopt;
}

bool IsWindowsSpotlightActive() {
  if (auto bgType = ReadRegDWord(kRegExplorerWallpapers, L"BackgroundType")) {
    return *bgType == 3;
  }
  return ReadRegDWord(kRegDesktopSpotlight, L"EnabledState").value_or(0) != 0;
}

bool WriteRegDWord(const wchar_t* subKey, const wchar_t* name, DWORD value) {
  HKEY key = nullptr;
  if (RegCreateKeyExW(HKEY_CURRENT_USER, subKey, 0, nullptr,
                        REG_OPTION_NON_VOLATILE, KEY_WRITE, nullptr, &key,
                        nullptr) != ERROR_SUCCESS) {
    return false;
  }
  const LSTATUS res =
      RegSetValueExW(key, name, 0, REG_DWORD,
                     reinterpret_cast<const BYTE*>(&value), sizeof(value));
  RegCloseKey(key);
  return res == ERROR_SUCCESS;
}

bool WriteRegRaw(const wchar_t* subKey,
                 const wchar_t* name,
                 const RegValueSnapshot& snap) {
  if (!snap.present) {
    HKEY key = nullptr;
    const LSTATUS openRes =
        RegOpenKeyExW(HKEY_CURRENT_USER, subKey, 0, KEY_WRITE, &key);
    if (openRes == ERROR_FILE_NOT_FOUND) {
      return true;
    }
    if (openRes != ERROR_SUCCESS) {
      return false;
    }
    const LSTATUS res = RegDeleteValueW(key, name);
    RegCloseKey(key);
    return res == ERROR_SUCCESS || res == ERROR_FILE_NOT_FOUND;
  }
  HKEY key = nullptr;
  if (RegCreateKeyExW(HKEY_CURRENT_USER, subKey, 0, nullptr,
                        REG_OPTION_NON_VOLATILE, KEY_WRITE, nullptr, &key,
                        nullptr) != ERROR_SUCCESS) {
    return false;
  }
  const LSTATUS res = RegSetValueExW(
      key, name, 0, snap.type,
      snap.data.empty() ? nullptr : snap.data.data(),
      static_cast<DWORD>(snap.data.size()));
  RegCloseKey(key);
  return res == ERROR_SUCCESS;
}

bool WriteRegBinary(const wchar_t* subKey,
                    const wchar_t* name,
                    const std::vector<BYTE>& data) {
  RegValueSnapshot snap;
  snap.present = true;
  snap.type = REG_BINARY;
  snap.data = data;
  return WriteRegRaw(subKey, name, snap);
}

// Generates an 8-slot Windows 11 AccentPalette (32 bytes, 8 * RRGGBB00) from
// a base COLORREF, progressing from light tints (slots 0..2) through the base
// accent (slot 3) to darker shades (slots 4..7).
std::vector<BYTE> BuildAccentPalette(COLORREF base) {
  const double r = GetRValue(base);
  const double g = GetGValue(base);
  const double b = GetBValue(base);
  // Blend weights toward white (>0) or black (<0) matching Windows' progression.
  static constexpr double kSteps[8] = {0.58, 0.40, 0.22, 0.0,
                                       -0.18, -0.35, -0.52, -0.68};
  std::vector<BYTE> palette;
  palette.reserve(32);
  for (double step : kSteps) {
    auto mix = [&](double c) -> BYTE {
      double v = step >= 0 ? c + (255.0 - c) * step : c * (1.0 + step);
      int iv = static_cast<int>(std::lround(std::clamp(v, 0.0, 255.0)));
      return static_cast<BYTE>(iv);
    };
    palette.push_back(mix(r));
    palette.push_back(mix(g));
    palette.push_back(mix(b));
    palette.push_back(0x00);
  }
  return palette;
}

// ---------------------------------------------------------------------------
// Baseline persistence (pre-Maprisma Windows defaults)
// ---------------------------------------------------------------------------

std::wstring BaselineFilePath() {
  PWSTR localAppData = nullptr;
  if (FAILED(SHGetKnownFolderPath(FOLDERID_LocalAppData, KF_FLAG_DEFAULT,
                                  nullptr, &localAppData))) {
    return {};
  }
  std::wstring dir(localAppData);
  CoTaskMemFree(localAppData);
  return dir + L"\\Maprisma\\Settings\\Themes\\windows-baseline.dat";
}

// Simple key -> value store; keys are ASCII identifiers like
// "reg:personalize:AppsUseLightTheme" or "wallpaper:0:device".
using BaselineStore = std::map<std::string, std::string>;

std::optional<BaselineStore> LoadBaseline() {
  BaselineStore store;
  const auto path = BaselineFilePath();
  if (path.empty()) return std::nullopt;
  std::error_code ec;
  const std::filesystem::path fsPath(path);
  const bool exists = std::filesystem::exists(fsPath, ec);
  if (ec) return std::nullopt;
  if (!exists) return store;
  std::ifstream in(fsPath, std::ios::binary);
  if (!in.is_open()) return std::nullopt;
  bool sawVersion = false;
  std::string line;
  while (std::getline(in, line)) {
    if (!line.empty() && line.back() == '\r') line.pop_back();
    if (line.empty()) continue;
    auto eq = line.find('=');
    if (eq == std::string::npos || eq == 0) return std::nullopt;
    const std::string key = line.substr(0, eq);
    if (key == "version") {
      if (line.substr(eq + 1) != "1") return std::nullopt;
      sawVersion = true;
      continue;
    }
    store[key] = line.substr(eq + 1);
  }
  if (in.bad() || !sawVersion || store.empty()) return std::nullopt;
  return store;
}

template <typename IntT>
std::optional<IntT> ParseIntStrict(const std::string& text) {
  if (text.empty()) return std::nullopt;
  IntT value{};
  const char* begin = text.data();
  const char* end = begin + text.size();
  const auto res = std::from_chars(begin, end, value);
  if (res.ec != std::errc() || res.ptr != end) return std::nullopt;
  return value;
}

bool SaveBaseline(const BaselineStore& store) {
  const auto path = BaselineFilePath();
  if (path.empty()) return false;
  std::filesystem::path fsPath(path);
  std::error_code ec;
  std::filesystem::create_directories(fsPath.parent_path(), ec);
  if (ec) return false;
  if (store.empty()) {
    std::error_code rmEc;
    std::filesystem::remove(fsPath, rmEc);
    if (rmEc) return false;
    std::error_code exEc;
    const bool stillExists = std::filesystem::exists(fsPath, exEc);
    return !exEc && !stillExists;
  }
  const auto tmpPath = path + L".tmp";
  {
    std::ofstream out(std::filesystem::path(tmpPath),
                      std::ios::binary | std::ios::trunc);
    if (!out.is_open()) return false;
    out << "version=1\n";
    for (const auto& [k, v] : store) {
      if (k == "version") continue;
      out << k << "=" << v << "\n";
    }
    out.flush();
    if (!out.good()) return false;
  }
  return MoveFileExW(tmpPath.c_str(), path.c_str(),
                     MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH) != 0;
}

std::string EncodeRegSnapshot(const RegValueSnapshot& snap) {
  if (!snap.present) return "absent";
  std::ostringstream oss;
  oss << "present:" << snap.type << ":"
      << HexEncode(snap.data.data(), snap.data.size());
  return oss.str();
}

std::optional<RegValueSnapshot> DecodeRegSnapshot(const std::string& raw) {
  if (raw == "absent") {
    RegValueSnapshot snap;
    snap.ok = true;
    return snap;
  }
  if (raw.rfind("present:", 0) != 0) return std::nullopt;
  auto second = raw.find(':', 8);
  if (second == std::string::npos) return std::nullopt;
  auto parsedType = ParseIntStrict<DWORD>(raw.substr(8, second - 8));
  if (!parsedType) return std::nullopt;
  auto bytes = HexDecode(raw.substr(second + 1));
  if (!bytes) return std::nullopt;
  RegValueSnapshot snap;
  snap.ok = true;
  snap.present = true;
  snap.type = *parsedType;
  snap.data = std::move(*bytes);
  return snap;
}

bool CaptureRegIfMissing(BaselineStore& store,
                         const std::string& id,
                         const wchar_t* subKey,
                         const wchar_t* name) {
  if (store.find(id) != store.end()) return true;
  const auto snap = ReadRegValue(subKey, name);
  if (!snap.ok) return false;
  store[id] = EncodeRegSnapshot(snap);
  return true;
}

bool HasBaseline() {
  const auto path = BaselineFilePath();
  if (path.empty()) return false;
  std::error_code ec;
  return std::filesystem::exists(std::filesystem::path(path), ec);
}

// ---------------------------------------------------------------------------
// Wallpaper helpers (COM IDesktopWallpaper + SPI fallback)
// ---------------------------------------------------------------------------

std::optional<std::wstring> ReadSpiWallpaper() {
  wchar_t buf[MAX_PATH * 4]{};
  if (SystemParametersInfoW(SPI_GETDESKWALLPAPER,
                            static_cast<UINT>(std::size(buf)), buf, 0)) {
    return std::wstring(buf);
  }
  return std::nullopt;
}

std::optional<std::wstring> ReadRegString(const wchar_t* subKey,
                                          const wchar_t* name) {
  DWORD size = 0;
  if (RegGetValueW(HKEY_CURRENT_USER, subKey, name, RRF_RT_REG_SZ, nullptr,
                   nullptr, &size) != ERROR_SUCCESS ||
      size < sizeof(wchar_t)) {
    return std::nullopt;
  }
  std::wstring buf(size / sizeof(wchar_t), L'\0');
  if (RegGetValueW(HKEY_CURRENT_USER, subKey, name, RRF_RT_REG_SZ, nullptr,
                   buf.data(), &size) != ERROR_SUCCESS) {
    return std::nullopt;
  }
  if (!buf.empty()) {
    const auto nul = buf.find(L'\0');
    if (nul != std::wstring::npos) buf.resize(nul);
  }
  return buf;
}

// Older shells have no workspace wallpaper service. Keep the existing
// monitor path there, but do not claim success after a partial enumeration.
bool ReadWorkspaces(desktops::Snapshot& snapshot) {
  const DWORD build = WindowsBuildNumber();
  if (build != 26100 && build != 26200 && build != 26300) return true;
  const HRESULT hr = snapshot.Read();
  if (SUCCEEDED(hr)) return true;
  if (!snapshot.manager && (hr == E_NOINTERFACE || hr == REGDB_E_CLASSNOTREG ||
                            hr == E_NOTIMPL)) return true;
  return false;
}

// Compare the recorded location, even when a drive has been disconnected.
// Only the direct cache directory created by Settings owns an override.
bool IsThemeCacheImage(const std::wstring& image,
                       const std::filesystem::path& themes) {
  if (image.empty() || themes.empty()) return false;
  const auto parent = std::filesystem::path(image).parent_path().lexically_normal();
  const auto cache = (themes / L".wallpaper-cache").lexically_normal();
  return _wcsicmp(parent.c_str(), cache.c_str()) == 0;
}

bool CaptureWallpaperBaseline(
    BaselineStore& store, const desktops::Snapshot& workspaces,
    std::vector<std::filesystem::path>* outCreatedFiles = nullptr,
    bool* outSkippedUnrestorable = nullptr) {
  if (outSkippedUnrestorable) *outSkippedUnrestorable = false;
  auto capIt = store.find("wallpaper:captured");
  const bool alreadyCapturedCom =
      capIt != store.end() && capIt->second == "com";
  if (capIt != store.end() && !alreadyCapturedCom) return true;

  UINT existingCount = 0;
  std::set<std::string> knownDevs;
  if (alreadyCapturedCom) {
    auto countIt = store.find("wallpaper:count");
    auto countOpt = countIt == store.end()
                        ? std::optional<UINT>(0)
                        : ParseIntStrict<UINT>(countIt->second);
    if (!countOpt) return false;
    existingCount = *countOpt;
    for (UINT i = 0; i < existingCount; ++i) {
      auto devIt = store.find("wallpaper:dev:" + std::to_string(i));
      if (devIt != store.end()) knownDevs.insert(devIt->second);
    }
  }

  const auto baselineFile = BaselineFilePath();
  if (baselineFile.empty()) return false;
  const std::filesystem::path backupDir =
      std::filesystem::path(baselineFile).parent_path() / L".baseline-wallpapers";
  std::error_code ec;
  std::filesystem::create_directories(backupDir, ec);

  const std::string captureTag =
      "cap_" + std::to_string(GetTickCount64()) + "_";
  std::vector<std::filesystem::path> createdBackupFiles;
  auto failCleanup = [&]() {
    for (const auto& f : createdBackupFiles) {
      std::error_code rmEc;
      std::filesystem::remove(f, rmEc);
    }
    return false;
  };
  auto backupFileCopy = [&](const std::wstring& src, const std::string& keyName) {
    if (src.empty() || g_shuttingDown.load()) return std::string();
    std::filesystem::path srcPath(src);
    std::error_code copyEc;
    if (!std::filesystem::is_regular_file(srcPath, copyEc)) return std::string();
    std::wstring dstName =
        Utf16FromUtf8(captureTag + keyName) + srcPath.extension().wstring();
    std::filesystem::path dstPath = backupDir / dstName;
    if (std::filesystem::equivalent(srcPath, dstPath, copyEc)) {
      std::string utf8 = Utf8FromUtf16(dstPath.c_str());
      return HexEncode(reinterpret_cast<const BYTE*>(utf8.data()), utf8.size());
    }
    auto progressCb = [](LARGE_INTEGER, LARGE_INTEGER, LARGE_INTEGER,
                         LARGE_INTEGER, DWORD, DWORD, HANDLE, HANDLE,
                         LPVOID) -> DWORD {
      return g_shuttingDown.load() ? PROGRESS_CANCEL : PROGRESS_CONTINUE;
    };
    if (CopyFileExW(srcPath.c_str(), dstPath.c_str(), progressCb, nullptr,
                    nullptr, 0) != 0) {
      createdBackupFiles.push_back(dstPath);
      std::string utf8 = Utf8FromUtf16(dstPath.c_str());
      return HexEncode(reinterpret_cast<const BYTE*>(utf8.data()), utf8.size());
    }
    return std::string();
  };

  ComPtr<IDesktopWallpaper> dw;
  if (SUCCEEDED(CoCreateInstance(__uuidof(DesktopWallpaper), nullptr,
                                 CLSCTX_ALL, IID_PPV_ARGS(&dw)))) {
    UINT count = 0;
    if (SUCCEEDED(dw->GetMonitorDevicePathCount(&count))) {
      BaselineStore pending;
      bool allDisabled = false;
      bool hasSlideshow = false;
      bool dssEnabled = true;
      if (!alreadyCapturedCom) {
        DESKTOP_SLIDESHOW_STATE slideState{};
        ComPtr<IShellItemArray> slideItems;
        if (FAILED(dw->GetStatus(&slideState))) {
          return false;
        }
        dssEnabled = (slideState & DSS_ENABLED) != 0;
        if ((slideState & DSS_SLIDESHOW) != 0) {
          hasSlideshow = true;
          if (FAILED(dw->GetSlideshow(&slideItems)) || !slideItems) {
            return false;
          }
          DWORD slideCount = 0;
          if (FAILED(slideItems->GetCount(&slideCount)) || slideCount == 0 ||
              slideCount > 256) {
            return false;
          }
          pending["wallpaper:slideshow_count"] = std::to_string(slideCount);
          DESKTOP_SLIDESHOW_OPTIONS slideOpts = DSO_SHUFFLEIMAGES;
          UINT slideTick = 1800000;
          if (FAILED(dw->GetSlideshowOptions(&slideOpts, &slideTick))) {
            return false;
          }
          pending["wallpaper:slideshow_opts"] =
              std::to_string(static_cast<unsigned int>(slideOpts));
          pending["wallpaper:slideshow_tick"] = std::to_string(slideTick);
          for (DWORD s = 0; s < slideCount; ++s) {
            ComPtr<IShellItem> item;
            PWSTR fsPath = nullptr;
            if (FAILED(slideItems->GetItemAt(s, &item)) || !item ||
                FAILED(item->GetDisplayName(SIGDN_FILESYSPATH, &fsPath)) ||
                !fsPath) {
              if (fsPath) CoTaskMemFree(fsPath);
              return false;
            }
            std::string utf8 = Utf8FromUtf16(fsPath);
            CoTaskMemFree(fsPath);
            pending["wallpaper:slideshow:" + std::to_string(s)] =
                HexEncode(reinterpret_cast<const BYTE*>(utf8.data()), utf8.size());
          }
        }
        LPWSTR globalWp = nullptr;
        const HRESULT ghr = dw->GetWallpaper(nullptr, &globalWp);
        const bool globalEmpty = !globalWp || *globalWp == L'\0';
        if (globalWp) CoTaskMemFree(globalWp);
        if (ghr == S_FALSE && globalEmpty) {
          allDisabled = true;
        }
      }

      UINT capturedCount = existingCount;
      bool sawAnyWallpaper = false;
      for (UINT i = 0; i < count; ++i) {
        LPWSTR devId = nullptr;
        if (FAILED(dw->GetMonitorDevicePathAt(i, &devId)) || !devId) {
          return failCleanup();
        }
        RECT rc{};
        const HRESULT rectHr = dw->GetMonitorRECT(devId, &rc);
        if (rectHr == S_FALSE) {
          CoTaskMemFree(devId);
          continue;
        }
        if (FAILED(rectHr)) {
          CoTaskMemFree(devId);
          return failCleanup();
        }
        std::string devUtf8 = Utf8FromUtf16(devId);
        std::string devHex = HexEncode(
            reinterpret_cast<const BYTE*>(devUtf8.data()), devUtf8.size());
        if (alreadyCapturedCom && knownDevs.count(devHex)) {
          CoTaskMemFree(devId);
          continue;
        }
        knownDevs.insert(devHex);
        const std::string idxStr = std::to_string(capturedCount);
        pending["wallpaper:dev:" + idxStr] = devHex;
        LPWSTR wp = nullptr;
        const HRESULT wpHr = dw->GetWallpaper(devId, &wp);
        CoTaskMemFree(devId);
        if (FAILED(wpHr)) {
          if (wp) CoTaskMemFree(wp);
          return failCleanup();
        }
        std::wstring wpWide = wp ? std::wstring(wp) : std::wstring();
        if (wp) CoTaskMemFree(wp);
        if (!wpWide.empty()) {
          allDisabled = false;
          sawAnyWallpaper = true;
        }
        std::string wpUtf8 = Utf8FromUtf16(wpWide.c_str());
        pending["wallpaper:path:" + idxStr] = HexEncode(
            reinterpret_cast<const BYTE*>(wpUtf8.data()), wpUtf8.size());
        auto copyHex = backupFileCopy(wpWide, "mon_" + idxStr);
        if (!wpWide.empty() && copyHex.empty()) {
          return failCleanup();
        }
        if (!copyHex.empty()) {
          pending["wallpaper:copy:" + idxStr] = copyHex;
        }
        ++capturedCount;
      }

      pending["wallpaper:count"] = std::to_string(capturedCount);
      if (!alreadyCapturedCom) {
        DESKTOP_WALLPAPER_POSITION pos = DWPOS_FILL;
        if (SUCCEEDED(dw->GetPosition(&pos))) {
          pending["wallpaper:pos"] = std::to_string(static_cast<int>(pos));
        }
        COLORREF bg = 0;
        if (SUCCEEDED(dw->GetBackgroundColor(&bg))) {
          pending["wallpaper:bg"] =
              std::to_string(static_cast<unsigned long>(bg));
        }
        // DSS_ENABLED indicates slideshow availability rather than whether a
        // static picture wallpaper is enabled.
        const bool effectiveDisabled =
            allDisabled ||
            (!sawAnyWallpaper && (!hasSlideshow || !dssEnabled));
        pending["wallpaper:bg_disabled"] = effectiveDisabled ? "1" : "0";
        const bool isSolid =
            ReadRegDWord(kRegExplorerWallpapers, L"BackgroundType")
                        .value_or(0) == 1;
        pending["wallpaper:solid_color"] = isSolid ? "1" : "0";
        if (effectiveDisabled && !isSolid) {
          auto hiddenWp = ReadRegString(L"Control Panel\\Desktop", L"Wallpaper");
          if (hiddenWp && !hiddenWp->empty()) {
            std::string hiddenUtf8 = Utf8FromUtf16(hiddenWp->c_str());
            pending["wallpaper:disabled_path"] = HexEncode(
                reinterpret_cast<const BYTE*>(hiddenUtf8.data()),
                hiddenUtf8.size());
            auto disCopyHex = backupFileCopy(*hiddenWp, "disabled");
            if (disCopyHex.empty()) {
              return failCleanup();
            }
            pending["wallpaper:copy:disabled"] = disCopyHex;
          } else {
            if (outSkippedUnrestorable) *outSkippedUnrestorable = true;
            return failCleanup();
          }
        }
        pending["wallpaper:captured"] = "com";
      }
      // Explorer stores its own wallpaper per desktop, independently of
      // IDesktopWallpaper's per-monitor state. Keep originals across reapply,
      // including desktops added after the initial theme was installed.
      if (workspaces.items.size() > 1) {
        for (const auto& item : workspaces.items) {
          const std::string key = "workspace:" + item.id;
          const std::string inherited = "wallpaper:inherited:" + item.id;
          if (store.count("wallpaper:" + key) || store.count(inherited)) continue;
          // A new desktop may inherit the monitor background or our cached
          // theme. A desktop-wide override is reversible only when the
          // monitor originals agree. Otherwise leave inheritance intact.
          if (item.path.empty() || (alreadyCapturedCom &&
              IsThemeCacheImage(item.path, backupDir.parent_path()))) {
            const auto& originals = alreadyCapturedCom ? store : pending;
            const UINT countSaved = alreadyCapturedCom ? existingCount : capturedCount;
            const auto firstImage = originals.find("wallpaper:path:0");
            bool shared = countSaved > 0 && firstImage != originals.end() &&
                          !firstImage->second.empty();
            for (UINT n = 1; shared && n < countSaved; ++n) {
              const auto image = originals.find("wallpaper:path:" + std::to_string(n));
              shared = image != originals.end() && image->second == firstImage->second;
            }
            if (!shared) {
              // No override means the monitors still own this desktop. An
              // explicit cached path, however, must follow future changes
              // and be cleared on Restore, never replaced with monitor 0.
              if (item.path.empty()) {
                pending[inherited] = "1";
              } else {
                pending["wallpaper:" + key] = "";
              }
              continue;
            }
            pending["wallpaper:" + key] = firstImage->second;
            const auto copy = originals.find("wallpaper:copy:0");
            if (copy != originals.end()) pending["wallpaper:copy:" + key] = copy->second;
            continue;
          }
          const auto utf8 = Utf8FromUtf16(item.path.c_str());
          pending["wallpaper:" + key] =
              HexEncode(reinterpret_cast<const BYTE*>(utf8.data()), utf8.size());
          if (!item.path.empty()) {
            auto copy = backupFileCopy(item.path, "desktop_" + item.id);
            if (copy.empty()) return failCleanup();
            pending["wallpaper:copy:" + key] = std::move(copy);
          }
        }
      }
      for (auto& kv : pending) {
        store[kv.first] = std::move(kv.second);
      }
      if (outCreatedFiles) {
        outCreatedFiles->insert(outCreatedFiles->end(),
                                createdBackupFiles.begin(),
                                createdBackupFiles.end());
      }
      return true;
    }
  }
  return false;
}

std::vector<std::string> CollectLiveWallpaperPaths(
    bool* outComplete = nullptr,
    std::vector<std::string>* outAttached = nullptr) {
  std::set<std::wstring> seen;
  if (outAttached) outAttached->clear();
  bool complete = false;
  ComPtr<IDesktopWallpaper> dw;
  if (SUCCEEDED(CoCreateInstance(__uuidof(DesktopWallpaper), nullptr,
                                 CLSCTX_ALL, IID_PPV_ARGS(&dw)))) {
    UINT count = 0;
    if (SUCCEEDED(dw->GetMonitorDevicePathCount(&count))) {
      complete = true;
      for (UINT i = 0; i < count; ++i) {
        LPWSTR devId = nullptr;
        if (FAILED(dw->GetMonitorDevicePathAt(i, &devId)) || !devId) {
          complete = false;
          continue;
        }
        RECT rc{};
        const HRESULT rectHr = dw->GetMonitorRECT(devId, &rc);
        if (FAILED(rectHr)) {
          complete = false;
        }
        LPWSTR wp = nullptr;
        const HRESULT wpHr = dw->GetWallpaper(devId, &wp);
        if (FAILED(wpHr)) {
          complete = false;
        } else {
          std::wstring wpStr = wp ? std::wstring(wp) : std::wstring();
          if (!wpStr.empty()) seen.insert(wpStr);
          if (outAttached && rectHr == S_OK) {
            outAttached->push_back(Utf8FromUtf16(wpStr.c_str()));
          }
        }
        if (wp) CoTaskMemFree(wp);
        CoTaskMemFree(devId);
      }
    }
  }
  if (auto spi = ReadSpiWallpaper(); spi && !spi->empty()) {
    seen.insert(*spi);
  }
  desktops::Snapshot workspaces;
  if (!ReadWorkspaces(workspaces)) complete = false;
  for (const auto& item : workspaces.items) {
    if (!item.path.empty()) seen.insert(item.path);
  }
  if (outComplete) *outComplete = complete;
  std::vector<std::string> out;
  out.reserve(seen.size());
  for (const auto& w : seen) {
    std::string utf8 = Utf8FromUtf16(w.c_str());
    if (!utf8.empty()) out.push_back(std::move(utf8));
  }
  return out;
}

bool IsOwnedBackupFile(const std::filesystem::path& candidate,
                       const std::filesystem::path& backupDir) {
  std::error_code ec;
  if (candidate.empty() || std::filesystem::is_symlink(candidate, ec) ||
      !std::filesystem::is_regular_file(candidate, ec)) {
    return false;
  }
  std::filesystem::path normDir =
      std::filesystem::weakly_canonical(backupDir, ec);
  if (ec) normDir = backupDir.lexically_normal();
  ec.clear();
  std::filesystem::path normCand =
      std::filesystem::weakly_canonical(candidate, ec);
  if (ec) normCand = candidate.lexically_normal();
  if (_wcsicmp(normCand.parent_path().c_str(), normDir.c_str()) != 0) {
    return false;
  }
  const std::wstring fname = normCand.filename().wstring();
  return fname.rfind(L"cap_", 0) == 0 &&
         (fname.find(L"_mon_") != std::wstring::npos ||
          fname.find(L"_disabled") != std::wstring::npos);
}

bool RestoreManagedTaskbarAccent(BaselineStore& baseline, bool& outOk) {
  outOk = true;
  if (baseline.find("taskbar:managed") == baseline.end()) return false;
  bool restoredTb = false;
  if (auto snapIt = baseline.find("reg:pers:ColorPrevalence");
      snapIt != baseline.end()) {
    if (auto snap = DecodeRegSnapshot(snapIt->second)) {
      restoredTb = WriteRegRaw(kRegPersonalize, L"ColorPrevalence", *snap);
    }
  }
  if (restoredTb) {
    baseline.erase("reg:pers:ColorPrevalence");
    baseline.erase("taskbar:managed");
    outOk = SaveBaseline(baseline);
  } else {
    outOk = false;
  }
  return true;
}

std::vector<std::wstring> CapturedWallpaperMonitorIds(const BaselineStore& store) {
  std::vector<std::wstring> ids;
  auto capIt = store.find("wallpaper:captured");
  if (capIt == store.end() || capIt->second != "com") return ids;
  auto countIt = store.find("wallpaper:count");
  auto countOpt = countIt == store.end()
                      ? std::optional<UINT>(0)
                      : ParseIntStrict<UINT>(countIt->second);
  if (!countOpt) return ids;
  ids.reserve(*countOpt);
  for (UINT i = 0; i < *countOpt; ++i) {
    auto devIt = store.find("wallpaper:dev:" + std::to_string(i));
    if (devIt == store.end()) {
      ids.clear();
      return ids;
    }
    auto bytes = HexDecode(devIt->second);
    if (!bytes) {
      ids.clear();
      return ids;
    }
    std::wstring wide = Utf16FromUtf8(std::string(
        reinterpret_cast<const char*>(bytes->data()), bytes->size()));
    if (!wide.empty()) ids.push_back(std::move(wide));
  }
  return ids;
}

bool ApplyWallpaperPath(const std::wstring& path,
                        const BaselineStore& store,
                        const desktops::Snapshot& workspaces,
                        bool& outAnyApplied) {
  outAnyApplied = false;
  const auto monitorIds = CapturedWallpaperMonitorIds(store);
  if (monitorIds.empty()) return false;
  std::set<std::wstring> capturedSet(monitorIds.begin(), monitorIds.end());
  ComPtr<IDesktopWallpaper> dw;
  if (SUCCEEDED(CoCreateInstance(__uuidof(DesktopWallpaper), nullptr,
                                 CLSCTX_ALL, IID_PPV_ARGS(&dw)))) {
    UINT count = 0;
    if (FAILED(dw->GetMonitorDevicePathCount(&count))) return false;
    bool appliedAny = false;
    bool allOk = true;
    for (UINT i = 0; i < count; ++i) {
      LPWSTR devId = nullptr;
      if (FAILED(dw->GetMonitorDevicePathAt(i, &devId)) || !devId) {
        allOk = false;
        continue;
      }
      RECT rc{};
      const HRESULT rectHr = dw->GetMonitorRECT(devId, &rc);
      if (rectHr == S_FALSE) {
        CoTaskMemFree(devId);
        continue;
      }
      if (FAILED(rectHr)) {
        CoTaskMemFree(devId);
        allOk = false;
        continue;
      }
      if (capturedSet.find(devId) == capturedSet.end()) {
        CoTaskMemFree(devId);
        allOk = false;
        continue;
      }
      if (SUCCEEDED(dw->SetWallpaper(devId, path.c_str()))) {
        appliedAny = true;
      } else {
        allOk = false;
      }
      CoTaskMemFree(devId);
    }
    if (appliedAny && allOk && workspaces.items.size() > 1) {
      for (const auto& item : workspaces.items) {
        if (store.count("wallpaper:inherited:" + item.id)) continue;
        if (!store.count("wallpaper:workspace:" + item.id) ||
            !workspaces.Set(item, path)) {
          allOk = false;
          break;
        }
      }
    }
    outAnyApplied = appliedAny;
    return appliedAny && allOk;
  }
  return false;
}

bool FilesEqual(const std::filesystem::path& a,
                const std::filesystem::path& b) {
  std::error_code ec;
  if (!std::filesystem::is_regular_file(a, ec) ||
      !std::filesystem::is_regular_file(b, ec)) {
    return false;
  }
  const auto szA = std::filesystem::file_size(a, ec);
  if (ec) return false;
  const auto szB = std::filesystem::file_size(b, ec);
  if (ec || szA != szB) return false;
  std::ifstream fa(a, std::ios::binary);
  std::ifstream fb(b, std::ios::binary);
  if (!fa.is_open() || !fb.is_open()) return false;
  constexpr size_t kChunk = 65536;
  std::vector<char> ba(kChunk), bb(kChunk);
  while (fa && fb) {
    fa.read(ba.data(), kChunk);
    fb.read(bb.data(), kChunk);
    if (fa.gcount() != fb.gcount()) return false;
    if (fa.gcount() > 0 &&
        std::memcmp(ba.data(), bb.data(),
                    static_cast<size_t>(fa.gcount())) != 0) {
      return false;
    }
  }
  return fa.eof() && fb.eof();
}

std::wstring ChooseBaselineWallpaperPath(
    const std::wstring& origPath,
    const std::optional<std::wstring>& copyPath) {
  std::error_code ec;
  const std::filesystem::path origFs(origPath);
  const bool origExists =
      !origPath.empty() && std::filesystem::is_regular_file(origFs, ec);
  if (copyPath && !copyPath->empty()) {
    const std::filesystem::path copyFs(*copyPath);
    if (std::filesystem::is_regular_file(copyFs, ec)) {
      if (origExists && FilesEqual(origFs, copyFs)) {
        return origPath;
      }
      return *copyPath;
    }
  }
  return origExists ? origPath : std::wstring();
}

void PruneRetainedBackupCopies(
    const std::vector<std::filesystem::path>& newlyRetained) {
  const auto baselineFile = BaselineFilePath();
  if (baselineFile.empty()) return;
  const std::filesystem::path backupDir =
      std::filesystem::path(baselineFile).parent_path() /
      L".baseline-wallpapers";
  const std::filesystem::path manifestPath = backupDir / L"retained.dat";
  std::error_code ec;
  if (newlyRetained.empty() && !std::filesystem::exists(manifestPath, ec)) {
    return;
  }

  std::vector<std::filesystem::path> candidates;
  if (std::filesystem::exists(manifestPath, ec)) {
    std::ifstream in(manifestPath, std::ios::binary);
    std::string line;
    while (std::getline(in, line)) {
      if (!line.empty() && line.back() == '\r') line.pop_back();
      if (auto bytes = HexDecode(line)) {
        std::wstring wide = Utf16FromUtf8(std::string(
            reinterpret_cast<const char*>(bytes->data()), bytes->size()));
        if (!wide.empty()) candidates.emplace_back(std::move(wide));
      }
    }
  }
  candidates.insert(candidates.end(), newlyRetained.begin(),
                    newlyRetained.end());

  bool liveComplete = false;
  std::vector<std::filesystem::path> livePaths;
  for (const auto& u8 : CollectLiveWallpaperPaths(&liveComplete)) {
    std::wstring wide = Utf16FromUtf8(u8);
    if (!wide.empty()) livePaths.emplace_back(std::move(wide));
  }

  std::vector<std::filesystem::path> stillNeeded;
  for (const auto& cand : candidates) {
    if (!IsOwnedBackupFile(cand, backupDir)) continue;
    bool dup = false;
    for (const auto& existing : stillNeeded) {
      if (std::filesystem::equivalent(cand, existing, ec)) {
        dup = true;
        break;
      }
    }
    if (dup) continue;
    bool isNew = false;
    for (const auto& nr : newlyRetained) {
      if (std::filesystem::equivalent(cand, nr, ec)) {
        isNew = true;
        break;
      }
    }
    if (isNew || !liveComplete) {
      stillNeeded.push_back(cand);
      continue;
    }
    bool inUse = false;
    for (const auto& lp : livePaths) {
      if (std::filesystem::equivalent(cand, lp, ec)) {
        inUse = true;
        break;
      }
    }
    if (inUse) {
      stillNeeded.push_back(cand);
    } else {
      std::filesystem::remove(cand, ec);
    }
  }

  if (stillNeeded.empty()) {
    std::filesystem::remove(manifestPath, ec);
    if (std::filesystem::exists(backupDir, ec) &&
        std::filesystem::is_empty(backupDir, ec)) {
      std::filesystem::remove(backupDir, ec);
    }
  } else {
    std::filesystem::create_directories(backupDir, ec);
    const std::filesystem::path tmp = backupDir / L"retained.dat.tmp";
    {
      std::ofstream out(tmp, std::ios::binary | std::ios::trunc);
      if (out.is_open()) {
        for (const auto& p : stillNeeded) {
          std::string utf8 = Utf8FromUtf16(p.c_str());
          out << HexEncode(reinterpret_cast<const BYTE*>(utf8.data()),
                           utf8.size())
              << "\n";
        }
        out.flush();
      }
    }
    MoveFileExW(tmp.c_str(), manifestPath.c_str(),
                MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH);
  }
}

bool RestoreWallpaperBaseline(const BaselineStore& store,
                              std::vector<std::filesystem::path>& usedPaths) {
  auto cap = store.find("wallpaper:captured");
  if (cap == store.end()) return true;
  auto decodeHexUtf16 = [](const std::string& hex) -> std::optional<std::wstring> {
    auto bytes = HexDecode(hex);
    if (!bytes) return std::nullopt;
    return Utf16FromUtf8(
        std::string(reinterpret_cast<const char*>(bytes->data()), bytes->size()));
  };
  if (cap->second == "com") {
    ComPtr<IDesktopWallpaper> dw;
    if (FAILED(CoCreateInstance(__uuidof(DesktopWallpaper), nullptr,
                                CLSCTX_ALL, IID_PPV_ARGS(&dw)))) {
      return false;
    }
    auto countIt = store.find("wallpaper:count");
    auto countOpt = countIt == store.end()
        ? std::optional<UINT>(0)
        : ParseIntStrict<UINT>(countIt->second);
    if (!countOpt) return false;
    bool disableWallpaper = false;
    if (auto disIt = store.find("wallpaper:bg_disabled");
        disIt != store.end() && disIt->second == "1") {
      disableWallpaper = true;
    }
    const bool solidColor = [&]() {
      auto it = store.find("wallpaper:solid_color");
      return it != store.end() && it->second == "1";
    }();
    const bool hasSlideshow =
        store.find("wallpaper:slideshow_count") != store.end();
    bool allEmpty = *countOpt > 0;
    for (UINT i = 0; i < *countOpt; ++i) {
      auto pathIt = store.find("wallpaper:path:" + std::to_string(i));
      if (pathIt == store.end()) {
        allEmpty = false;
        break;
      }
      auto wp = decodeHexUtf16(pathIt->second);
      if (!wp || !wp->empty()) {
        allEmpty = false;
        break;
      }
    }
    if (allEmpty && !hasSlideshow) disableWallpaper = true;
    bool ok = true;
    for (UINT i = 0; i < *countOpt; ++i) {
      auto devIt = store.find("wallpaper:dev:" + std::to_string(i));
      auto pathIt = store.find("wallpaper:path:" + std::to_string(i));
      if (devIt == store.end() || pathIt == store.end()) {
        ok = false;
        continue;
      }
      auto dev = decodeHexUtf16(devIt->second);
      auto wp = decodeHexUtf16(pathIt->second);
      if (!dev || !wp) {
        ok = false;
        continue;
      }
      if (wp->empty()) {
        const HRESULT clrHr = dw->SetWallpaper(dev->c_str(), L"");
        if (FAILED(clrHr) && !disableWallpaper && !solidColor) {
          ok = false;
        }
        continue;
      }
      std::optional<std::wstring> copyPath;
      auto copyIt = store.find("wallpaper:copy:" + std::to_string(i));
      if (copyIt != store.end()) {
        copyPath = decodeHexUtf16(copyIt->second);
      }
      const std::wstring restorePath =
          ChooseBaselineWallpaperPath(*wp, copyPath);
      if (restorePath.empty() ||
          FAILED(dw->SetWallpaper(dev->c_str(), restorePath.c_str()))) {
        ok = false;
      } else {
        usedPaths.emplace_back(restorePath);
      }
    }
    // Put each surviving desktop back by GUID, even if it changed order.
    // Slideshows, solid colors and disabled backgrounds are restored below.
    const auto first = store.lower_bound("wallpaper:workspace:");
    if (first != store.end() && first->first.rfind("wallpaper:workspace:", 0) == 0 &&
        !hasSlideshow && !disableWallpaper && !solidColor) {
      desktops::Snapshot workspaces;
      // After a Windows upgrade the private interface may be unavailable.
      // Finish the supported monitor settings, but keep the backup for retry.
      if (!ReadWorkspaces(workspaces) || !workspaces.manager) {
        ok = false;
        workspaces.items.clear();
      }
      for (const auto& item : workspaces.items) {
        const std::string key = "workspace:" + item.id;
        auto found = store.find("wallpaper:" + key);
        if (found == store.end()) continue;
        if (found->second.empty()) {
          // A desktop created while the theme was active had no earlier
          // image of its own. Only clear a remaining app-owned override.
          const auto baseline = BaselineFilePath();
          if (item.path.empty()) continue;
          if (baseline.empty()) {
            ok = false;
            continue;
          }
          if (IsThemeCacheImage(item.path, std::filesystem::path(baseline).parent_path()) &&
              !workspaces.Set(item, L"")) ok = false;
          continue;
        }
        auto original = decodeHexUtf16(found->second);
        if (!original) return false;
        std::optional<std::wstring> copy;
        auto saved = store.find("wallpaper:copy:" + key);
        if (saved != store.end()) copy = decodeHexUtf16(saved->second);
        auto path = ChooseBaselineWallpaperPath(*original, copy);
        if ((!original->empty() && path.empty()) || !workspaces.Set(item, path)) {
          ok = false;
        } else if (!path.empty()) {
          usedPaths.emplace_back(path);
        }
      }
    }
    if (auto posIt = store.find("wallpaper:pos"); posIt != store.end()) {
      if (auto posVal = ParseIntStrict<int>(posIt->second)) {
        if (FAILED(dw->SetPosition(
                static_cast<DESKTOP_WALLPAPER_POSITION>(*posVal)))) {
          ok = false;
        }
      } else {
        ok = false;
      }
    }
    if (auto bgIt = store.find("wallpaper:bg"); bgIt != store.end()) {
      if (auto bgVal = ParseIntStrict<unsigned long>(bgIt->second)) {
        if (FAILED(dw->SetBackgroundColor(static_cast<COLORREF>(*bgVal)))) {
          ok = false;
        }
      } else {
        ok = false;
      }
    }
    if (auto slideCountIt = store.find("wallpaper:slideshow_count");
        slideCountIt != store.end()) {
      auto slideCountOpt = ParseIntStrict<DWORD>(slideCountIt->second);
      if (!slideCountOpt || *slideCountOpt == 0 || *slideCountOpt > 256) {
        ok = false;
      } else {
        std::vector<PCIDLIST_ABSOLUTE> pidls;
        pidls.reserve(*slideCountOpt);
        bool pidlsOk = true;
        for (DWORD s = 0; s < *slideCountOpt; ++s) {
          auto it = store.find("wallpaper:slideshow:" + std::to_string(s));
          if (it == store.end()) {
            pidlsOk = false;
            break;
          }
          auto path = decodeHexUtf16(it->second);
          PIDLIST_ABSOLUTE pidl = nullptr;
          if (!path || FAILED(SHParseDisplayName(path->c_str(), nullptr, &pidl,
                                                0, nullptr)) ||
              !pidl) {
            pidlsOk = false;
            break;
          }
          pidls.push_back(pidl);
        }
        if (pidlsOk && !pidls.empty()) {
          ComPtr<IShellItemArray> arr;
          if (SUCCEEDED(SHCreateShellItemArrayFromIDLists(
                  static_cast<UINT>(pidls.size()), pidls.data(), &arr)) &&
              arr) {
            if (FAILED(dw->SetSlideshow(arr.Get()))) ok = false;
            auto optsIt = store.find("wallpaper:slideshow_opts");
            auto tickIt = store.find("wallpaper:slideshow_tick");
            if (optsIt != store.end() && tickIt != store.end()) {
              auto opts = ParseIntStrict<unsigned int>(optsIt->second);
              auto tick = ParseIntStrict<UINT>(tickIt->second);
              if (opts && tick) {
                if (FAILED(dw->SetSlideshowOptions(
                        static_cast<DESKTOP_SLIDESHOW_OPTIONS>(*opts),
                        *tick))) {
                  ok = false;
                }
              } else {
                ok = false;
              }
            }
          } else {
            ok = false;
          }
        } else {
          ok = false;
        }
        for (PCIDLIST_ABSOLUTE p : pidls) {
          CoTaskMemFree(const_cast<PIDLIST_ABSOLUTE>(p));
        }
      }
    }
    auto disabledPathIt = store.find("wallpaper:disabled_path");
    if (disabledPathIt != store.end()) {
      auto disOrig = decodeHexUtf16(disabledPathIt->second);
      std::optional<std::wstring> disCopy;
      if (auto cIt = store.find("wallpaper:copy:disabled"); cIt != store.end()) {
        disCopy = decodeHexUtf16(cIt->second);
      }
      const std::wstring restoreDis =
          disOrig ? ChooseBaselineWallpaperPath(*disOrig, disCopy)
                  : std::wstring();
      if (restoreDis.empty() ||
          SystemParametersInfoW(SPI_SETDESKWALLPAPER, 0,
                                const_cast<wchar_t*>(restoreDis.c_str()),
                                SPIF_UPDATEINIFILE) == 0) {
        ok = false;
      } else {
        usedPaths.emplace_back(restoreDis);
      }
    } else if (solidColor || (allEmpty && !hasSlideshow)) {
      if (SystemParametersInfoW(SPI_SETDESKWALLPAPER, 0,
                                const_cast<wchar_t*>(L""),
                                SPIF_UPDATEINIFILE) == 0) {
        ok = false;
      }
    }
    if (disableWallpaper && !solidColor) {
      if (FAILED(dw->Enable(FALSE))) {
        ok = false;
      }
    }
    return ok;
  }
  if (cap->second == "spi") {
    auto it = store.find("wallpaper:spi");
    if (it == store.end()) return false;
    auto wp = decodeHexUtf16(it->second);
    if (!wp) return false;
    std::error_code ec;
    std::optional<std::wstring> copyPath;
    if (auto copyIt = store.find("wallpaper:spi_copy");
        copyIt != store.end()) {
      copyPath = decodeHexUtf16(copyIt->second);
    }
    const std::wstring restorePath = wp->empty()
        ? std::wstring()
        : ChooseBaselineWallpaperPath(*wp, copyPath);
    if (!wp->empty() && restorePath.empty()) {
      return false;
    }
    if (!restorePath.empty() &&
        !std::filesystem::is_regular_file(std::filesystem::path(restorePath), ec)) {
      return false;
    }
    if (SystemParametersInfoW(SPI_SETDESKWALLPAPER, 0,
                              const_cast<wchar_t*>(restorePath.c_str()),
                              SPIF_UPDATEINIFILE) != 0) {
      if (!restorePath.empty()) {
        usedPaths.emplace_back(restorePath);
      }
      DWORD_PTR res = 0;
      SendMessageTimeoutW(HWND_BROADCAST, WM_SETTINGCHANGE, SPI_SETDESKWALLPAPER,
                          0, SMTO_ABORTIFHUNG, 300, &res);
      return true;
    }
    return false;
  }
  return false;
}

// ---------------------------------------------------------------------------
// Broadcast helper
// ---------------------------------------------------------------------------

void BroadcastThemeChange(bool colorsChanged, bool metricsChanged) {
  if (g_shuttingDown.load()) return;
  DWORD_PTR res = 0;
  if (colorsChanged) {
    SendMessageTimeoutW(HWND_BROADCAST, WM_SETTINGCHANGE, 0,
                        reinterpret_cast<LPARAM>(L"ImmersiveColorSet"),
                        SMTO_ABORTIFHUNG, 300, &res);
    SendMessageTimeoutW(HWND_BROADCAST, WM_THEMECHANGED, 0, 0,
                        SMTO_ABORTIFHUNG, 300, &res);
  }
  if (metricsChanged) {
    SendMessageTimeoutW(HWND_BROADCAST, WM_SETTINGCHANGE, 0,
                        reinterpret_cast<LPARAM>(L"WindowMetrics"),
                        SMTO_ABORTIFHUNG, 300, &res);
    SendMessageTimeoutW(HWND_BROADCAST, WM_SETTINGCHANGE, 0,
                        reinterpret_cast<LPARAM>(L"Policy"),
                        SMTO_ABORTIFHUNG, 300, &res);
  }
}

// ---------------------------------------------------------------------------
// Installed fonts enumeration
// ---------------------------------------------------------------------------

int CALLBACK EnumFontProc(const LOGFONTW* lf,
                          const TEXTMETRICW* /*tm*/,
                          DWORD /*type*/,
                          LPARAM lparam) {
  auto* out = reinterpret_cast<std::set<std::string>*>(lparam);
  if (lf && lf->lfFaceName[0] != L'\0' && lf->lfFaceName[0] != L'@') {
    std::string utf8 = Utf8FromUtf16(lf->lfFaceName);
    if (!utf8.empty()) out->insert(utf8);
  }
  return 1;
}

EncodableList InstalledFonts() {
  std::set<std::string> names;
  HDC hdc = GetDC(nullptr);
  if (hdc) {
    LOGFONTW lf{};
    lf.lfCharSet = DEFAULT_CHARSET;
    EnumFontFamiliesExW(hdc, &lf, EnumFontProc,
                        reinterpret_cast<LPARAM>(&names), 0);
    ReleaseDC(nullptr, hdc);
  }
  EncodableList list;
  list.reserve(names.size());
  for (const auto& name : names) {
    list.emplace_back(name);
  }
  return list;
}

bool FontExists(const std::wstring& family) {
  if (family.empty() || family.size() >= LF_FACESIZE) return false;
  HDC hdc = GetDC(nullptr);
  if (!hdc) return false;
  LOGFONTW lf{};
  lf.lfCharSet = DEFAULT_CHARSET;
  wcsncpy_s(lf.lfFaceName, family.c_str(), _TRUNCATE);
  std::set<std::string> found;
  EnumFontFamiliesExW(hdc, &lf, EnumFontProc,
                      reinterpret_cast<LPARAM>(&found), 0);
  ReleaseDC(nullptr, hdc);
  return !found.empty();
}

// ---------------------------------------------------------------------------
// Platform-thread HWND frame styling
// ---------------------------------------------------------------------------

struct CachedWindowFrame {
  bool valid = false;
  bool hasDark = false;
  bool dark = false;
  std::optional<std::string> caption;
  std::optional<std::string> text;
  std::optional<std::string> border;
};

CachedWindowFrame g_lastWindowFrame;

void ApplyWindowFrameValues(HWND window, const CachedWindowFrame& frame) {
  if (!window || !IsWindow(window) || !frame.valid) return;
  const DWORD build = WindowsBuildNumber();
  if (IsHighContrastActive()) {
    if (build >= 22000) {
      COLORREF defCr = DWMWA_COLOR_DEFAULT;
      DwmSetWindowAttribute(window, DWMWA_CAPTION_COLOR, &defCr, sizeof(defCr));
      DwmSetWindowAttribute(window, DWMWA_TEXT_COLOR, &defCr, sizeof(defCr));
      DwmSetWindowAttribute(window, DWMWA_BORDER_COLOR, &defCr, sizeof(defCr));
    }
    return;
  }
  if (frame.hasDark) {
    BOOL d = frame.dark ? TRUE : FALSE;
    DwmSetWindowAttribute(window, DWMWA_USE_IMMERSIVE_DARK_MODE, &d, sizeof(d));
  }
  if (build >= 22000) {
    auto applyColor = [&](const std::optional<std::string>& val, DWORD attr) {
      if (!val) return;
      COLORREF cr = DWMWA_COLOR_DEFAULT;
      if (*val != "default") {
        if (auto parsed = ParseHexRgb(*val)) {
          cr = *parsed;
        }
      }
      DwmSetWindowAttribute(window, attr, &cr, sizeof(cr));
    };
    applyColor(frame.caption, DWMWA_CAPTION_COLOR);
    applyColor(frame.text, DWMWA_TEXT_COLOR);
    applyColor(frame.border, DWMWA_BORDER_COLOR);
  }
}

void ApplySettingsWindowFrame(HWND window, const EncodableMap& args) {
  if (!window || !IsWindow(window)) return;
  CachedWindowFrame next;
  next.valid = true;
  if (auto dark = GetMapBool(args, "dark")) {
    next.hasDark = true;
    next.dark = *dark;
  }
  next.caption = GetMapString(args, "caption");
  next.text = GetMapString(args, "text");
  next.border = GetMapString(args, "border");
  g_lastWindowFrame = next;
  ApplyWindowFrameValues(window, g_lastWindowFrame);
}

// ---------------------------------------------------------------------------
// Serialized worker queue
// ---------------------------------------------------------------------------

struct PendingThemeReply {
  std::unique_ptr<flutter::MethodResult<EncodableValue>> reply;
  EncodableValue value;
  std::optional<std::string> error;
  bool ready = false;
};

std::mutex g_queueMutex;
std::condition_variable g_queueCv;
std::deque<std::pair<WPARAM, std::function<EncodableValue()>>> g_jobs;
std::map<WPARAM, PendingThemeReply> g_pending;
std::thread g_worker;
HANDLE g_workerDoneEvent = nullptr;
WPARAM g_nextId = 0;

void EnqueueThemeJob(
    HWND window,
    std::unique_ptr<flutter::MethodResult<EncodableValue>> result,
    std::function<EncodableValue()> op) {
  WPARAM id = 0;
  {
    std::lock_guard<std::mutex> lock(g_queueMutex);
    if (g_shuttingDown.load()) {
      result->Error("shutdown", "Window closing");
      return;
    }
    id = ++g_nextId;
    g_pending.emplace(
        id, PendingThemeReply{std::move(result), EncodableValue(), std::nullopt, false});
    g_jobs.emplace_back(id, std::move(op));
  }
  g_queueCv.notify_one();
}

void StartWorker(HWND window) {
  g_shuttingDown.store(false);
  HANDLE doneEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  g_workerDoneEvent = doneEvent;
  g_worker = std::thread([window, doneEvent]() {
    CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    while (true) {
      std::pair<WPARAM, std::function<EncodableValue()>> job;
      {
        std::unique_lock<std::mutex> lock(g_queueMutex);
        g_queueCv.wait(lock, [] {
          return g_shuttingDown.load() || !g_jobs.empty();
        });
        if (g_shuttingDown.load() && g_jobs.empty()) break;
        job = std::move(g_jobs.front());
        g_jobs.pop_front();
      }
      if (g_shuttingDown.load()) break;
      EncodableValue out;
      std::optional<std::string> errMsg;
      try {
        out = job.second();
      } catch (const std::exception& e) {
        errMsg = e.what();
      } catch (...) {
        errMsg = "native_error";
      }
      bool postReady = false;
      {
        std::lock_guard<std::mutex> lock(g_queueMutex);
        auto it = g_pending.find(job.first);
        if (it != g_pending.end()) {
          it->second.value = std::move(out);
          it->second.error = std::move(errMsg);
          it->second.ready = true;
          postReady = !g_shuttingDown.load();
        }
      }
      if (postReady) {
        PostMessageW(window, kThemeReady, job.first, 0);
      }
    }
    CoUninitialize();
    if (doneEvent) SetEvent(doneEvent);
  });
}

// ---------------------------------------------------------------------------
// Core operations (executed on STA worker thread)
// ---------------------------------------------------------------------------

EncodableMap ReadCapabilities() {
  EncodableMap out;
  const DWORD build = WindowsBuildNumber();
  out[EncodableValue("build")] = EncodableValue(static_cast<int>(build));
  out[EncodableValue("supports_window_colors")] = EncodableValue(build >= 22000);
  out[EncodableValue("high_contrast")] = EncodableValue(IsHighContrastActive());
  out[EncodableValue("has_backup")] = EncodableValue(HasBaseline());

  if (auto apps = ReadRegDWord(kRegPersonalize, L"AppsUseLightTheme")) {
    out[EncodableValue("apps_light")] = EncodableValue(*apps != 0);
  }
  if (auto sys = ReadRegDWord(kRegPersonalize, L"SystemUsesLightTheme")) {
    out[EncodableValue("system_light")] = EncodableValue(*sys != 0);
  }
  if (auto borderPrev = ReadRegDWord(kRegDwm, L"ColorPrevalence")) {
    out[EncodableValue("border_accent")] = EncodableValue(*borderPrev != 0);
  }
  if (auto tbPrev = ReadRegDWord(kRegPersonalize, L"ColorPrevalence")) {
    out[EncodableValue("taskbar_accent")] = EncodableValue(*tbPrev != 0);
  }
  if (auto acc = ReadRegDWord(kRegDwm, L"AccentColor")) {
    COLORREF cr = RGB(*acc & 0xFF, (*acc >> 8) & 0xFF, (*acc >> 16) & 0xFF);
    out[EncodableValue("accent")] = EncodableValue(FormatColorRef(cr));
  }
  auto scale = ReadRegDWord(kRegAccessibility, L"TextScaleFactor");
  out[EncodableValue("text_scale")] =
      EncodableValue(static_cast<int>(scale.value_or(100)));

  NONCLIENTMETRICSW ncm{};
  ncm.cbSize = sizeof(ncm);
  if (SystemParametersInfoW(SPI_GETNONCLIENTMETRICS, sizeof(ncm), &ncm, 0)) {
    out[EncodableValue("font_family")] =
        EncodableValue(Utf8FromUtf16(ncm.lfMessageFont.lfFaceName));
    const UINT metricsDpi = GetDpiForSystem();
    const int d = metricsDpi > 0 ? static_cast<int>(metricsDpi) : 96;
    const int pt = std::max(6, -MulDiv(ncm.lfMessageFont.lfHeight, 72, d));
    out[EncodableValue("font_size_pt")] = EncodableValue(pt);
  }
  if (auto wp = ReadSpiWallpaper()) {
    out[EncodableValue("wallpaper")] = EncodableValue(Utf8FromUtf16(wp->c_str()));
  }
  bool liveComplete = false;
  std::vector<std::string> attachedRaw;
  EncodableList liveWps;
  for (const auto& p : CollectLiveWallpaperPaths(&liveComplete, &attachedRaw)) {
    liveWps.emplace_back(p);
  }
  EncodableList attachedWps;
  for (const auto& p : attachedRaw) {
    attachedWps.emplace_back(p);
  }
  out[EncodableValue("live_wallpapers")] = EncodableValue(liveWps);
  out[EncodableValue("attached_wallpapers")] = EncodableValue(attachedWps);
  out[EncodableValue("live_wallpapers_complete")] = EncodableValue(liveComplete);
  return out;
}

bool CaptureAccentBaseline(BaselineStore& store, bool captureTaskbar) {
  return CaptureRegIfMissing(store, "reg:dwm:AccentColor", kRegDwm,
                             L"AccentColor") &&
         CaptureRegIfMissing(store, "reg:dwm:ColorizationColor", kRegDwm,
                             L"ColorizationColor") &&
         CaptureRegIfMissing(store, "reg:dwm:ColorizationAfterglow", kRegDwm,
                             L"ColorizationAfterglow") &&
         CaptureRegIfMissing(store, "reg:dwm:ColorPrevalence", kRegDwm,
                             L"ColorPrevalence") &&
         CaptureRegIfMissing(store, "reg:acc:AccentColorMenu",
                             kRegExplorerAccent, L"AccentColorMenu") &&
         CaptureRegIfMissing(store, "reg:acc:StartColorMenu",
                             kRegExplorerAccent, L"StartColorMenu") &&
         CaptureRegIfMissing(store, "reg:acc:AccentPalette",
                             kRegExplorerAccent, L"AccentPalette") &&
         (!captureTaskbar ||
          CaptureRegIfMissing(store, "reg:pers:ColorPrevalence",
                              kRegPersonalize, L"ColorPrevalence"));
}

EncodableMap ApplyThemeEffects(const EncodableMap& args) {
  EncodableList applied;
  EncodableList skipped;
  EncodableList failed;

  auto baselineOpt = LoadBaseline();
  if (!baselineOpt) {
    EncodableList failedAll{EncodableValue("baseline")};
    EncodableMap err;
    err[EncodableValue("applied")] = EncodableValue(applied);
    err[EncodableValue("skipped")] = EncodableValue(skipped);
    err[EncodableValue("failed")] = EncodableValue(failedAll);
    err[EncodableValue("has_backup")] = EncodableValue(HasBaseline());
    return err;
  }
  BaselineStore baseline = std::move(*baselineOpt);
  bool colorsBroadcast = false;
  bool metricsBroadcast = false;
  bool wallpaperInUse = false;
  const bool highContrast = IsHighContrastActive();
  const bool autoColorization =
      ReadRegDWord(kRegDesktop, L"AutoColorization").value_or(0) != 0;
  bool autoAccentBaselineFailed = false;

  // 1. Wallpaper
  if (auto wp = GetMapString(args, "wallpaper"); wp && !wp->empty()) {
    std::wstring wide = Utf16FromUtf8(*wp);
    std::error_code ec;
    if (wide.empty() ||
        !std::filesystem::is_regular_file(std::filesystem::path(wide), ec)) {
      failed.emplace_back("wallpaper");
    } else if (IsWindowsSpotlightActive()) {
      skipped.emplace_back("wallpaper");
    } else {
      BaselineStore nextBaseline = baseline;
      std::vector<std::filesystem::path> createdCopies;
      bool skippedDisabled = false;
      desktops::Snapshot workspaces;
      const bool wallpaperCaptured =
          ReadWorkspaces(workspaces) &&
          CaptureWallpaperBaseline(nextBaseline, workspaces, &createdCopies,
                                   &skippedDisabled);
      bool autoAccentCaptured = true;
      if (wallpaperCaptured && autoColorization && !highContrast) {
        // When automatic accent coloring is enabled, snapshot the original
        // DWM/Explorer accent before changing the desktop wallpaper.
        autoAccentCaptured = CaptureAccentBaseline(nextBaseline, false);
        if (!autoAccentCaptured) {
          autoAccentBaselineFailed = true;
        }
      }
      if (!wallpaperCaptured) {
        if (skippedDisabled) {
          skipped.emplace_back("wallpaper");
        } else {
          failed.emplace_back("wallpaper");
        }
      } else if (!autoAccentCaptured || !SaveBaseline(nextBaseline)) {
        if (autoColorization && !highContrast) {
          autoAccentBaselineFailed = true;
        }
        std::error_code rmEc;
        for (const auto& f : createdCopies) {
          std::filesystem::remove(f, rmEc);
        }
        failed.emplace_back("wallpaper");
      } else {
        baseline = std::move(nextBaseline);
        if (ApplyWallpaperPath(wide, baseline, workspaces, wallpaperInUse)) {
          applied.emplace_back("wallpaper");
        } else {
          failed.emplace_back("wallpaper");
        }
        PruneRetainedBackupCopies({});
      }
    }
  }

  // 2. Windows Dark/Light mode
  if (auto mode = GetMapString(args, "mode");
      mode && (*mode == "dark" || *mode == "light")) {
    if (highContrast) {
      skipped.emplace_back("mode");
    } else {
      BaselineStore modeBaseline = baseline;
      if (!CaptureRegIfMissing(modeBaseline, "reg:pers:AppsUseLightTheme",
                               kRegPersonalize, L"AppsUseLightTheme") ||
          !CaptureRegIfMissing(modeBaseline, "reg:pers:SystemUsesLightTheme",
                               kRegPersonalize, L"SystemUsesLightTheme") ||
          !SaveBaseline(modeBaseline)) {
        failed.emplace_back("mode");
      } else {
        baseline = std::move(modeBaseline);
        const DWORD val = (*mode == "light") ? 1 : 0;
        const bool okA =
            WriteRegDWord(kRegPersonalize, L"AppsUseLightTheme", val);
        const bool okS =
            WriteRegDWord(kRegPersonalize, L"SystemUsesLightTheme", val);
        if (okA || okS) colorsBroadcast = true;
        if (okA && okS) {
          applied.emplace_back("mode");
        } else {
          failed.emplace_back("mode");
        }
      }
    }
  }

  // 3. Windows accent / border color (+ optional taskbar colorization)
  if (auto accentHex = GetMapString(args, "accent")) {
    auto cr = ParseHexRgb(*accentHex);
    if (!cr) {
      failed.emplace_back("accent");
    } else if (highContrast) {
      skipped.emplace_back("accent");
    } else if (autoAccentBaselineFailed) {
      failed.emplace_back("accent");
    } else {
      const auto tbAccent = GetMapBool(args, "taskbar_accent");
      const bool sysIsLight =
          ReadRegDWord(kRegPersonalize, L"SystemUsesLightTheme").value_or(1) !=
          0;
      const bool captureTaskbar = tbAccent && *tbAccent && !sysIsLight;
      BaselineStore accentBaseline = baseline;
      const bool captured =
          CaptureAccentBaseline(accentBaseline, captureTaskbar) &&
          (!autoColorization ||
           CaptureRegIfMissing(accentBaseline, "reg:desktop:AutoColorization",
                               kRegDesktop, L"AutoColorization"));
      if (captured && captureTaskbar) {
        // Persist ownership before changing ColorPrevalence so a later crash
        // or disabled taskbar toggle still knows to restore it.
        accentBaseline["taskbar:managed"] = "1";
      }
      if (!captured || !SaveBaseline(accentBaseline)) {
        failed.emplace_back("accent");
      } else {
        baseline = std::move(accentBaseline);
        const DWORD bgr =
            (static_cast<DWORD>(GetBValue(*cr)) << 16) |
            (static_cast<DWORD>(GetGValue(*cr)) << 8) |
            static_cast<DWORD>(GetRValue(*cr));
        const DWORD abgr = 0xFF000000u | bgr;
        const DWORD argb =
            0xC4000000u |
            (static_cast<DWORD>(GetRValue(*cr)) << 16) |
            (static_cast<DWORD>(GetGValue(*cr)) << 8) |
            static_cast<DWORD>(GetBValue(*cr));

        const bool borderAccent =
            GetMapBool(args, "border_accent").value_or(true);
        bool anyWrite = false;
        auto trackWrite = [&](bool w) {
          if (w) anyWrite = true;
          return w;
        };
        // An explicitly selected accent must survive wallpaper changes.
        bool ok = !autoColorization ||
                  trackWrite(WriteRegDWord(kRegDesktop, L"AutoColorization", 0));
        ok &= trackWrite(WriteRegDWord(kRegDwm, L"AccentColor", abgr));
        ok &= trackWrite(WriteRegDWord(kRegDwm, L"ColorizationColor", argb));
        ok &= trackWrite(
            WriteRegDWord(kRegDwm, L"ColorizationAfterglow", argb));
        ok &= trackWrite(WriteRegDWord(kRegDwm, L"ColorPrevalence",
                                       borderAccent ? 1 : 0));
        ok &= trackWrite(
            WriteRegDWord(kRegExplorerAccent, L"AccentColorMenu", abgr));
        ok &= trackWrite(
            WriteRegDWord(kRegExplorerAccent, L"StartColorMenu", abgr));
        ok &= trackWrite(WriteRegBinary(kRegExplorerAccent, L"AccentPalette",
                                        BuildAccentPalette(*cr)));
        if (tbAccent) {
          if (*tbAccent) {
            if (sysIsLight) {
              skipped.emplace_back("taskbar_accent");
            } else if (!trackWrite(WriteRegDWord(kRegPersonalize,
                                                 L"ColorPrevalence", 1))) {
              ok = false;
            }
          } else {
            bool tbOk = true;
            BaselineStore tbBaseline = baseline;
            if (RestoreManagedTaskbarAccent(tbBaseline, tbOk)) {
              anyWrite = true;
              if (tbOk) {
                baseline = std::move(tbBaseline);
              } else {
                ok = false;
              }
            }
          }
        }

        if (anyWrite) colorsBroadcast = true;
        if (ok) {
          applied.emplace_back("accent");
        } else {
          failed.emplace_back("accent");
        }
      }
    }
  } else if (auto tbAccent = GetMapBool(args, "taskbar_accent");
             tbAccent && !*tbAccent &&
             baseline.find("taskbar:managed") != baseline.end()) {
    if (highContrast) {
      skipped.emplace_back("taskbar_accent");
    } else {
      bool tbOk = true;
      BaselineStore tbBaseline = baseline;
      RestoreManagedTaskbarAccent(tbBaseline, tbOk);
      if (tbOk) {
        baseline = std::move(tbBaseline);
        applied.emplace_back("accent");
        colorsBroadcast = true;
      } else {
        failed.emplace_back("accent");
      }
    }
  }

  // 4. Windows Accessibility TextScaleFactor
  if (auto scale = GetMapInt(args, "text_scale")) {
    if (*scale < 100 || *scale > 200) {
      failed.emplace_back("text_scale");
    } else {
      BaselineStore scaleBaseline = baseline;
      if (!CaptureRegIfMissing(scaleBaseline, "reg:a11y:TextScaleFactor",
                               kRegAccessibility, L"TextScaleFactor") ||
          !SaveBaseline(scaleBaseline)) {
        failed.emplace_back("text_scale");
      } else {
        baseline = std::move(scaleBaseline);
        if (WriteRegDWord(kRegAccessibility, L"TextScaleFactor",
                          static_cast<DWORD>(*scale))) {
          applied.emplace_back("text_scale");
          metricsBroadcast = true;
        } else {
          failed.emplace_back("text_scale");
        }
      }
    }
  }

  // 5. Classic Win32 system font family & size (NONCLIENTMETRICSW)
  auto reqFont = GetMapString(args, "font_family");
  auto reqSize = GetMapInt(args, "font_size_pt");
  if ((reqFont && !reqFont->empty()) || reqSize) {
    bool valid = true;
    std::wstring wideFont;
    if (reqFont && !reqFont->empty()) {
      wideFont = Utf16FromUtf8(*reqFont);
      if (!FontExists(wideFont)) valid = false;
    }
    if (reqSize && (*reqSize < 8 || *reqSize > 18)) valid = false;
    NONCLIENTMETRICSW ncm{};
    ncm.cbSize = sizeof(ncm);
    if (!valid) {
      failed.emplace_back("system_font");
    } else if (!SystemParametersInfoW(SPI_GETNONCLIENTMETRICS, sizeof(ncm),
                                      &ncm, 0)) {
      failed.emplace_back("system_font");
    } else {
      BaselineStore fontBaseline = baseline;
      if (fontBaseline.find("ncm:bytes") == fontBaseline.end()) {
        fontBaseline["ncm:bytes"] =
            HexEncode(reinterpret_cast<const BYTE*>(&ncm), sizeof(ncm));
        const UINT capDpi = GetDpiForSystem();
        fontBaseline["ncm:dpi"] = std::to_string(
            capDpi > 0 ? static_cast<unsigned int>(capDpi) : 96u);
      }
      if (!SaveBaseline(fontBaseline)) {
        failed.emplace_back("system_font");
      } else {
        baseline = std::move(fontBaseline);
        if (!wideFont.empty()) {
          auto setFace = [&](LOGFONTW& lf) {
            wcsncpy_s(lf.lfFaceName, wideFont.c_str(), _TRUNCATE);
          };
          setFace(ncm.lfCaptionFont);
          setFace(ncm.lfSmCaptionFont);
          setFace(ncm.lfMenuFont);
          setFace(ncm.lfStatusFont);
          setFace(ncm.lfMessageFont);
        }
        if (reqSize) {
          const UINT metricsDpi = GetDpiForSystem();
          const int d = metricsDpi > 0 ? static_cast<int>(metricsDpi) : 96;
          const LONG h = -MulDiv(*reqSize, d, 72);
          ncm.lfCaptionFont.lfHeight = h;
          ncm.lfSmCaptionFont.lfHeight = h;
          ncm.lfMenuFont.lfHeight = h;
          ncm.lfStatusFont.lfHeight = h;
          ncm.lfMessageFont.lfHeight = h;
        }
        if (SystemParametersInfoW(SPI_SETNONCLIENTMETRICS, sizeof(ncm),
                                  &ncm, SPIF_UPDATEINIFILE)) {
          applied.emplace_back("system_font");
          metricsBroadcast = true;
        } else {
          failed.emplace_back("system_font");
        }
      }
    }
  }
  BroadcastThemeChange(colorsBroadcast, metricsBroadcast);

  EncodableMap result;
  result[EncodableValue("applied")] = EncodableValue(applied);
  result[EncodableValue("skipped")] = EncodableValue(skipped);
  result[EncodableValue("failed")] = EncodableValue(failed);
  result[EncodableValue("has_backup")] = EncodableValue(HasBaseline());
  result[EncodableValue("high_contrast")] = EncodableValue(highContrast);
  result[EncodableValue("wallpaper_in_use")] = EncodableValue(wallpaperInUse);
  bool liveComplete = false;
  EncodableList liveWps;
  for (const auto& p : CollectLiveWallpaperPaths(&liveComplete)) {
    liveWps.emplace_back(p);
  }
  result[EncodableValue("live_wallpapers")] = EncodableValue(liveWps);
  result[EncodableValue("live_wallpapers_complete")] =
      EncodableValue(liveComplete);
  return result;
}

EncodableMap RestoreWindowsBaseline() {
  auto storeOpt = LoadBaseline();
  EncodableList restored;
  EncodableList failed;
  if (!storeOpt) {
    failed.emplace_back("baseline");
    EncodableMap out;
    out[EncodableValue("restored")] = EncodableValue(restored);
    out[EncodableValue("failed")] = EncodableValue(failed);
    out[EncodableValue("has_backup")] = EncodableValue(HasBaseline());
    return out;
  }
  BaselineStore store = std::move(*storeOpt);
  if (store.empty()) {
    EncodableMap out;
    out[EncodableValue("restored")] = EncodableValue(restored);
    out[EncodableValue("failed")] = EncodableValue(failed);
    out[EncodableValue("has_backup")] = EncodableValue(false);
    return out;
  }

  bool colorsBroadcast = false;
  bool metricsBroadcast = false;

  auto restoreReg = [&](const std::string& id, const wchar_t* subKey,
                        const wchar_t* name, bool isColor, bool isMetric,
                        bool& touched) {
    auto it = store.find(id);
    if (it == store.end()) return true;
    touched = true;
    auto snap = DecodeRegSnapshot(it->second);
    if (!snap || !WriteRegRaw(subKey, name, *snap)) return false;
    store.erase(it);
    if (isColor) colorsBroadcast = true;
    if (isMetric) metricsBroadcast = true;
    return true;
  };

  std::vector<std::filesystem::path> pendingUsedPaths;
  std::vector<std::filesystem::path> pendingOwnedCopies;
  bool pruneWallpaperCopies = false;
  const bool hadWallpaper = store.find("wallpaper:captured") != store.end();
  bool wallpaperRestored = true;
  if (hadWallpaper) {
    if (RestoreWallpaperBaseline(store, pendingUsedPaths)) {
      restored.emplace_back("wallpaper");
      pruneWallpaperCopies = true;
      for (auto it = store.begin(); it != store.end();) {
        if (it->first.rfind("wallpaper:copy:", 0) == 0) {
          if (auto bytes = HexDecode(it->second)) {
            pendingOwnedCopies.emplace_back(Utf16FromUtf8(std::string(
                reinterpret_cast<const char*>(bytes->data()), bytes->size())));
          }
          it = store.erase(it);
        } else if (it->first.rfind("wallpaper:", 0) == 0) {
          it = store.erase(it);
        } else {
          ++it;
        }
      }
    } else {
      wallpaperRestored = false;
      failed.emplace_back("wallpaper");
    }
  }

  bool scaleTouched = false;
  const bool scaleOk = restoreReg("reg:a11y:TextScaleFactor", kRegAccessibility,
                                  L"TextScaleFactor", false, true, scaleTouched);
  if (scaleTouched) {
    if (scaleOk) restored.emplace_back("text_scale");
    else failed.emplace_back("text_scale");
  }

  if (auto it = store.find("ncm:bytes"); it != store.end()) {
    auto bytes = HexDecode(it->second);
    NONCLIENTMETRICSW saved{};
    NONCLIENTMETRICSW current{};
    current.cbSize = sizeof(current);
    if (bytes && bytes->size() == sizeof(saved) &&
        SystemParametersInfoW(SPI_GETNONCLIENTMETRICS, sizeof(current),
                              &current, 0)) {
      std::memcpy(&saved, bytes->data(), sizeof(saved));
      const UINT curDpiRaw = GetDpiForSystem();
      const UINT restoreDpi = curDpiRaw > 0 ? curDpiRaw : 96u;
      UINT captureDpi = restoreDpi;
      if (auto dpiIt = store.find("ncm:dpi"); dpiIt != store.end()) {
        if (auto parsedDpi = ParseIntStrict<UINT>(dpiIt->second);
            parsedDpi && *parsedDpi > 0) {
          captureDpi = *parsedDpi;
        }
      }
      auto rescaleLf = [&](LOGFONTW& dst, const LOGFONTW& src) {
        dst = src;
        if (captureDpi != restoreDpi && dst.lfHeight != 0) {
          dst.lfHeight = MulDiv(dst.lfHeight, static_cast<int>(restoreDpi),
                                static_cast<int>(captureDpi));
        }
      };
      rescaleLf(current.lfCaptionFont, saved.lfCaptionFont);
      rescaleLf(current.lfSmCaptionFont, saved.lfSmCaptionFont);
      rescaleLf(current.lfMenuFont, saved.lfMenuFont);
      rescaleLf(current.lfStatusFont, saved.lfStatusFont);
      rescaleLf(current.lfMessageFont, saved.lfMessageFont);
      if (SystemParametersInfoW(SPI_SETNONCLIENTMETRICS, sizeof(current),
                                &current, SPIF_UPDATEINIFILE)) {
        store.erase(it);
        store.erase("ncm:dpi");
        restored.emplace_back("system_font");
        metricsBroadcast = true;
      } else {
        failed.emplace_back("system_font");
      }
    } else {
      failed.emplace_back("system_font");
    }
  }

  bool modeTouched = false;
  bool modeOk = true;
  modeOk &= restoreReg("reg:pers:AppsUseLightTheme", kRegPersonalize,
                       L"AppsUseLightTheme", true, false, modeTouched);
  modeOk &= restoreReg("reg:pers:SystemUsesLightTheme", kRegPersonalize,
                       L"SystemUsesLightTheme", true, false, modeTouched);
  if (modeTouched) {
    if (modeOk) restored.emplace_back("mode");
    else failed.emplace_back("mode");
  }

  // Restore accent colors LAST after wallpaper restoration succeeds; if
  // wallpaper restoration failed, preserve accent snapshots so retrying
  // wallpaper restore will not leave auto-colorized desktop accents behind.
  if (!wallpaperRestored) {
    const bool hasAccentSnapshot =
        store.count("reg:desktop:AutoColorization") ||
        store.find("reg:dwm:AccentColor") != store.end() ||
        store.find("reg:dwm:ColorizationColor") != store.end() ||
        store.find("reg:dwm:ColorizationAfterglow") != store.end() ||
        store.find("reg:dwm:ColorPrevalence") != store.end() ||
        store.find("reg:acc:AccentColorMenu") != store.end() ||
        store.find("reg:acc:StartColorMenu") != store.end() ||
        store.find("reg:acc:AccentPalette") != store.end() ||
        store.find("reg:pers:ColorPrevalence") != store.end();
    if (hasAccentSnapshot) failed.emplace_back("accent");
  } else {
    bool accTouched = false;
    bool accOk = true;
    accOk &= restoreReg("reg:dwm:AccentColor", kRegDwm, L"AccentColor", true,
                        false, accTouched);
    accOk &= restoreReg("reg:dwm:ColorizationColor", kRegDwm,
                        L"ColorizationColor", true, false, accTouched);
    accOk &= restoreReg("reg:dwm:ColorizationAfterglow", kRegDwm,
                        L"ColorizationAfterglow", true, false, accTouched);
    accOk &= restoreReg("reg:dwm:ColorPrevalence", kRegDwm, L"ColorPrevalence",
                        true, false, accTouched);
    accOk &= restoreReg("reg:acc:AccentColorMenu", kRegExplorerAccent,
                        L"AccentColorMenu", true, false, accTouched);
    accOk &= restoreReg("reg:acc:StartColorMenu", kRegExplorerAccent,
                        L"StartColorMenu", true, false, accTouched);
    accOk &= restoreReg("reg:acc:AccentPalette", kRegExplorerAccent,
                        L"AccentPalette", true, false, accTouched);
    accOk &= restoreReg("reg:desktop:AutoColorization", kRegDesktop,
                        L"AutoColorization", true, false, accTouched);
    const bool tbRestoreOk = restoreReg(
        "reg:pers:ColorPrevalence", kRegPersonalize, L"ColorPrevalence", true,
        false, accTouched);
    accOk &= tbRestoreOk;
    if (tbRestoreOk) {
      store.erase("taskbar:managed");
    }
    if (accTouched) {
      if (accOk) restored.emplace_back("accent");
      else failed.emplace_back("accent");
    }
  }

  if (!SaveBaseline(store)) {
    failed.emplace_back("baseline");
  } else if (pruneWallpaperCopies) {
    // Prune backup copies only after the updated baseline has been persisted,
    // and record any still-live copy so future wallpaper switches can prune it.
    std::vector<std::filesystem::path> newlyRetained;
    const auto baselineFile = BaselineFilePath();
    if (!baselineFile.empty()) {
      const std::filesystem::path backupDir =
          std::filesystem::path(baselineFile).parent_path() /
          L".baseline-wallpapers";
      std::error_code ec;
      for (const auto& owned : pendingOwnedCopies) {
        if (!IsOwnedBackupFile(owned, backupDir)) continue;
        bool inUse = false;
        for (const auto& ap : pendingUsedPaths) {
          if (std::filesystem::equivalent(owned, ap, ec)) {
            inUse = true;
            break;
          }
        }
        if (inUse) {
          newlyRetained.push_back(owned);
        } else {
          std::filesystem::remove(owned, ec);
        }
      }
    }
    PruneRetainedBackupCopies(newlyRetained);
  }
  BroadcastThemeChange(colorsBroadcast, metricsBroadcast);

  EncodableMap out;
  out[EncodableValue("restored")] = EncodableValue(restored);
  out[EncodableValue("failed")] = EncodableValue(failed);
  out[EncodableValue("has_backup")] = EncodableValue(HasBaseline());
  return out;
}

}  // namespace

void FinishThemeRequest(WPARAM id) {
  std::unique_ptr<flutter::MethodResult<EncodableValue>> reply;
  EncodableValue value;
  std::optional<std::string> error;
  {
    std::lock_guard<std::mutex> lock(g_queueMutex);
    auto it = g_pending.find(id);
    if (it == g_pending.end() || !it->second.ready) return;
    reply = std::move(it->second.reply);
    value = std::move(it->second.value);
    error = std::move(it->second.error);
    g_pending.erase(it);
  }
  if (reply) {
    if (error) {
      reply->Error("theme_error", *error);
    } else {
      reply->Success(value);
    }
  }
}

void CancelThemeRequests() {
  g_lastWindowFrame = CachedWindowFrame{};
  {
    std::lock_guard<std::mutex> lock(g_queueMutex);
    g_shuttingDown.store(true);
    g_jobs.clear();
    g_pending.clear();
  }
  g_queueCv.notify_all();
  HANDLE doneEvent = g_workerDoneEvent;
  g_workerDoneEvent = nullptr;
  if (g_worker.joinable()) {
    if (doneEvent) {
      while (true) {
        const DWORD w = MsgWaitForMultipleObjects(
            1, &doneEvent, FALSE, INFINITE, QS_ALLINPUT);
        if (w == WAIT_OBJECT_0) break;
        if (w == WAIT_OBJECT_0 + 1) {
          MSG msg{};
          while (PeekMessageW(&msg, nullptr, 0, 0, PM_REMOVE)) {
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
          }
        } else {
          break;
        }
      }
    }
    g_worker.join();
  }
  if (doneEvent) CloseHandle(doneEvent);
}

void ReapplySettingsWindowFrame(HWND window) {
  ApplyWindowFrameValues(window, g_lastWindowFrame);
}

void RegisterThemeActions(flutter::BinaryMessenger* messenger, HWND window) {
  StartWorker(window);
  flutter::MethodChannel<EncodableValue> channel(
      messenger, kChannel, &flutter::StandardMethodCodec::GetInstance());
  channel.SetMethodCallHandler([window](const auto& call, auto result) {
    const auto& method = call.method_name();
    const auto* args =
        call.arguments() ? std::get_if<EncodableMap>(call.arguments()) : nullptr;

    if (method == "window_frame") {
      if (args) ApplySettingsWindowFrame(window, *args);
      result->Success(EncodableValue(true));
      return;
    }
    if (method == "capabilities") {
      EnqueueThemeJob(window, std::move(result), [] {
        return EncodableValue(ReadCapabilities());
      });
      return;
    }
    if (method == "fonts") {
      EnqueueThemeJob(window, std::move(result), [] {
        return EncodableValue(InstalledFonts());
      });
      return;
    }
    if (method == "apply") {
      const EncodableMap copy = args ? *args : EncodableMap{};
      EnqueueThemeJob(window, std::move(result), [copy] {
        return EncodableValue(ApplyThemeEffects(copy));
      });
      return;
    }
    if (method == "restore") {
      EnqueueThemeJob(window, std::move(result), [] {
        return EncodableValue(RestoreWindowsBaseline());
      });
      return;
    }
    result->NotImplemented();
  });
}
