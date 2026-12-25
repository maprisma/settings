#pragma once

#include <windows.h>
#include <string>

enum class LinkState : int { absent, owned, conflict, failed };

// The caller supplies the known folder so tests can use an isolated directory.
LinkState ManageLink(const std::wstring& directory, const std::wstring& title,
                     const std::wstring& target, const std::string& action);
