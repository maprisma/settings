#include "app_links.h"

#include <shlobj.h>
#include <wrl/client.h>
#include <filesystem>

using Microsoft::WRL::ComPtr;

LinkState ManageLink(const std::wstring& directory, const std::wstring& title,
                     const std::wstring& input, const std::string& action) {
  namespace fs = std::filesystem;
  const auto target = fs::path(input).lexically_normal().make_preferred().wstring();
  if (!fs::path(target).is_absolute() || title.size() > 128 ||
      directory.empty() || target.empty() || title.empty() ||
      title.find_first_not_of(L"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 -") !=
          std::wstring::npos) {
    return LinkState::failed;
  }
  const auto file = fs::path(directory) / (title + L".lnk");
  const auto working = fs::path(target).parent_path();
  const std::wstring marker = L"Maprisma Settings | " + title;
  const auto attributes = GetFileAttributesW(file.c_str());
  const bool exists = attributes != INVALID_FILE_ATTRIBUTES;
  if (!exists && GetLastError() != ERROR_FILE_NOT_FOUND) return LinkState::failed;
  if (!exists && action != "create") return LinkState::absent;
  if (exists && (attributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT))) {
    return LinkState::conflict;
  }

  ComPtr<IShellLinkW> link;
  ComPtr<IPersistFile> persist;
  if (FAILED(CoCreateInstance(CLSID_ShellLink, nullptr, CLSCTX_INPROC_SERVER,
                              IID_PPV_ARGS(&link))) || FAILED(link.As(&persist))) {
    return LinkState::failed;
  }

  if (exists) {
    wchar_t description[512]{}, path[MAX_PATH]{}, arguments[512]{};
    if (FAILED(persist->Load(file.c_str(), STGM_READ)) ||
        FAILED(link->GetDescription(description, 512)) || marker != description ||
        FAILED(link->GetPath(path, MAX_PATH, nullptr, SLGP_RAWPATH)) ||
        _wcsicmp(target.c_str(), path) != 0 ||
        FAILED(link->GetArguments(arguments, 512)) || arguments[0]) {
      return LinkState::conflict;
    }
    if (action != "remove") return LinkState::owned;
    persist.Reset();
    link.Reset();
    return DeleteFileW(file.c_str()) ? LinkState::absent : LinkState::failed;
  }

  const DWORD target_flags = GetFileAttributesW(target.c_str());
  if (target_flags == INVALID_FILE_ATTRIBUTES ||
      (target_flags & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)) ||
      target.size() >= MAX_PATH ||
      FAILED(link->SetPath(target.c_str())) ||
      FAILED(link->SetWorkingDirectory(working.c_str())) ||
      FAILED(link->SetDescription(marker.c_str())) ||
      FAILED(link->SetIconLocation(target.c_str(), 0))) {
    return LinkState::failed;
  }
  // Publish without replacing a shortcut created by another process.
  GUID guid{};
  wchar_t id[40]{};
  if (FAILED(CoCreateGuid(&guid)) || !StringFromGUID2(guid, id, 40)) {
    return LinkState::failed;
  }
  const auto temp = fs::path(directory) / (std::wstring(id) + L".lnk");
  if (FAILED(persist->Save(temp.c_str(), FALSE))) {
    DeleteFileW(temp.c_str());
    return LinkState::failed;
  }
  if (MoveFileW(temp.c_str(), file.c_str())) return LinkState::owned;
  const DWORD error = GetLastError();
  DeleteFileW(temp.c_str());
  return error == ERROR_ALREADY_EXISTS ? LinkState::conflict : LinkState::failed;
}
