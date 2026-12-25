#pragma once
#include <windows.h>
#include <flutter/binary_messenger.h>

void RegisterDesktopTools(flutter::BinaryMessenger* messenger, HWND window);
bool DesktopMessage(HWND window, UINT message, WPARAM wparam);
