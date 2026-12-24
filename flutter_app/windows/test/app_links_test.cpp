// Build from a Visual Studio Developer prompt in flutter_app/windows:
// cl /std:c++17 /EHsc test/app_links_test.cpp runner/app_links.cpp ole32.lib uuid.lib
#include "../runner/app_links.h"

#include <objbase.h>
#include <cassert>
#include <filesystem>
#include <fstream>

int wmain() {
  namespace fs = std::filesystem;
  assert(SUCCEEDED(CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED)));
  GUID guid{};
  wchar_t name[40]{};
  assert(SUCCEEDED(CoCreateGuid(&guid)) && StringFromGUID2(guid, name, 40));
  const auto dir = fs::temp_directory_path() / name;
  assert(fs::create_directory(dir));
  // CI often uses an 8.3 profile path. Exercise both spellings when available.
  wchar_t short_dir[MAX_PATH]{};
  const DWORD size = GetShortPathNameW(dir.c_str(), short_dir, MAX_PATH);
  const auto target_dir = size && size < MAX_PATH ? fs::path(short_dir) : dir;
  const auto exe = target_dir / L"app.exe";
  const auto file = dir / L"Maprisma Test.lnk";
  std::ofstream(exe) << "test";
  auto action = [&](const char* command) {
    return ManageLink(dir.wstring(), L"Maprisma Test", exe.wstring(), command);
  };
  assert(action("status") == LinkState::absent);
  assert(action("create") == LinkState::owned);
  assert(action("status") == LinkState::owned);
  assert(ManageLink(dir.wstring(), L"Maprisma Test", (dir / L"other.exe").wstring(),
                    "remove") == LinkState::conflict);
  assert(fs::exists(file));
  assert(fs::remove(exe));
  assert(action("remove") == LinkState::absent);
  assert(!fs::exists(file));
  std::ofstream(file) << "unrelated";
  assert(action("create") == LinkState::conflict);
  assert(action("remove") == LinkState::conflict);
  assert(fs::file_size(file) == 9);
  assert(fs::remove(file));
  assert(fs::remove(dir));
  CoUninitialize();
}
