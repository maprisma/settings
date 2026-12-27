#pragma once

#include <windows.h>
#include <flutter/binary_messenger.h>

constexpr UINT kThemeReady = WM_APP + 35;

void RegisterThemeActions(flutter::BinaryMessenger* messenger, HWND window);
void FinishThemeRequest(WPARAM id);
void CancelThemeRequests();
void ReapplySettingsWindowFrame(HWND window);
