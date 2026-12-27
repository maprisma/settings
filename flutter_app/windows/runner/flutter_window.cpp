#include "flutter_window.h"
#include "system_controls.h"
#include "desktop_tools.h"
#include "shell_actions.h"
#include "theme_actions.h"

#include <optional>

#include "flutter/generated_plugin_registrant.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  RegisterShellActions(flutter_controller_->engine()->messenger(), GetHandle());
  RegisterSystemControls(flutter_controller_->engine()->messenger(), GetHandle());
  RegisterDesktopTools(flutter_controller_->engine()->messenger(), GetHandle());
  RegisterThemeActions(flutter_controller_->engine()->messenger(), GetHandle());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  tray_host_.Initialize(
      flutter_controller_->engine()->messenger(), GetHandle(),
      WindowsTrayConfig{L"settings", L"Maprisma Settings",
                        L"Maprisma Settings", true},
      [this]() {
        HWND hwnd = GetHandle();
        if (hwnd) ::PostMessageW(hwnd, WM_CLOSE, 0, 0);
      });

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    if (!tray_host_.ShouldStartHidden()) {
      this->Show();
    }
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  tray_host_.Shutdown();
  CancelDeviceRequests();
  CancelThemeRequests();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (DesktopMessage(hwnd, message, wparam)) return 0;
  if (message == WM_DESTROY) ClearUpdateNotice(hwnd);
  if (message == kUpdateNotice && flutter_controller_ && flutter_controller_->engine()) {
    HandleUpdateNotice(hwnd, wparam, lparam, flutter_controller_->engine()->messenger());
    return 0;
  }
  if (message == kDeviceReady) {
    FinishDeviceRequest(wparam);
    return 0;
  }
  if (message == kThemeReady) {
    FinishThemeRequest(wparam);
    return 0;
  }
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  if (auto tray_res =
          tray_host_.HandleMessage(hwnd, message, wparam, lparam)) {
    return *tray_res;
  }

  switch (message) {
    case WM_FONTCHANGE:
      if (flutter_controller_ && flutter_controller_->engine()) {
        flutter_controller_->engine()->ReloadSystemFonts();
      }
      break;
  }

  const LRESULT res = Win32Window::MessageHandler(hwnd, message, wparam, lparam);
  if (message == WM_DWMCOLORIZATIONCOLORCHANGED || message == WM_SYSCOLORCHANGE) {
    ReapplySettingsWindowFrame(hwnd);
  }
  return res;
}
