#include "preset_layout.h"

#include <algorithm>
#include <cmath>
#include <vector>
#include <dwmapi.h>

namespace {
struct Candidates {
  HMONITOR monitor;
  size_t cap;
  std::vector<HWND> windows;
};

BOOL CALLBACK Collect(HWND window, LPARAM data) {
  auto& state = *reinterpret_cast<Candidates*>(data);
  DWORD pid = 0;
  GetWindowThreadProcessId(window, &pid);
  const auto ex = GetWindowLongPtrW(window, GWL_EXSTYLE);
  DWORD cloaked = 0;
  if (pid == GetCurrentProcessId() || !IsWindowVisible(window) || IsIconic(window) ||
      GetWindow(window, GW_OWNER) || (ex & (WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE)) ||
      !(GetWindowLongPtrW(window, GWL_STYLE) & WS_THICKFRAME) ||
      GetWindowTextLengthW(window) == 0 ||
      FAILED(DwmGetWindowAttribute(window, DWMWA_CLOAKED, &cloaked, sizeof(cloaked))) || cloaked ||
      MonitorFromWindow(window, MONITOR_DEFAULTTONULL) != state.monitor) return TRUE;
  state.windows.push_back(window);
  return state.windows.size() < state.cap;
}

struct MonitorChoice {
  const std::string& device;
  HMONITOR monitor = nullptr;
};
BOOL CALLBACK FindMonitor(HMONITOR monitor, HDC, LPRECT, LPARAM data) {
  auto& choice = *reinterpret_cast<MonitorChoice*>(data);
  MONITORINFOEXA info{};
  info.cbSize = sizeof(info);
  if (GetMonitorInfoA(monitor, &info) && choice.device == info.szDevice) {
    choice.monitor = monitor;
    return FALSE;
  }
  return TRUE;
}

RECT Cell(RECT area, bool horizontal, int index, int count, int gap) {
  LONG& start = horizontal ? area.left : area.top;
  LONG& end = horizontal ? area.right : area.bottom;
  const auto stride = static_cast<double>(end-start+gap)/count;
  end = start + std::lround((index+1)*stride)-gap;
  start += std::lround(index*stride);
  return area;
}
}

int ApplyWorkspaceLayout(const std::string& layout, int cap, double split,
                         int gap, const std::string& device) {
  if (cap < 1 || cap > 4 || !std::isfinite(split) || gap < 0 || gap > 24) return -1;
  if (layout == "native" || layout == "floating") return 0;
  if (layout != "one-window" && layout != "stacked" && layout != "grid" &&
      layout != "master-left" && layout != "master-right" &&
      layout != "columns" && layout != "side-by-side") return -1;
  split = std::clamp(split, 0.2, layout == "columns" ? 0.6 : 0.8);
  MonitorChoice choice{device};
  if (device.empty()) choice.monitor = MonitorFromPoint({0,0}, MONITOR_DEFAULTTOPRIMARY);
  else EnumDisplayMonitors(nullptr, nullptr, FindMonitor, reinterpret_cast<LPARAM>(&choice));
  MONITORINFO info{};
  info.cbSize = sizeof(info);
  if (!choice.monitor || !GetMonitorInfoW(choice.monitor, &info)) return -1;
  Candidates state{choice.monitor, static_cast<size_t>(cap), {}};
  EnumWindows(Collect, reinterpret_cast<LPARAM>(&state));
  RECT work = info.rcWork;
  InflateRect(&work, -gap, -gap);
  const int count = static_cast<int>(state.windows.size());
  std::vector<WINDOWPLACEMENT> previous;
  for (int i = 0; i < count; ++i) {
    RECT rect = work;
    if (count > 1 && layout != "one-window") {
      if (layout == "master-left" || layout == "master-right") {
        const LONG width = std::lround((work.right-work.left-gap)*split);
        if (layout == "master-left") {
          if (i == 0) rect.right = work.left+width; else rect.left = work.left+width+gap;
        } else {
          if (i == 0) rect.left = work.right-width; else rect.right = work.right-width-gap;
        }
        if (i) rect = Cell(rect, false, i-1, count-1, gap);
      } else if (layout == "grid") {
        const int rows = (count+1)/2;
        rect = Cell(Cell(work, false, i/2, rows, gap), true, i%2,
                    std::min(2,count-(i/2)*2), gap);
      } else if (layout == "columns" && count == 3) {
        const LONG usable = work.right-work.left-2*gap;
        const LONG center = std::lround(usable*split), left = (usable-center)/2;
        if (i==0) rect.right = rect.left+left;
        if (i==1) {rect.left += left+gap; rect.right=rect.left+center;}
        if (i==2) rect.left += left+center+2*gap;
      } else {
        const bool horizontal = layout != "stacked";
        if (count==2 && layout != "columns") {
          LONG& a = horizontal ? rect.left : rect.top;
          LONG& b = horizontal ? rect.right : rect.bottom;
          const LONG boundary = a+std::lround((b-a-gap)*split);
          if (i==0) b=boundary; else a=boundary+gap;
        } else rect=Cell(rect,horizontal,i,count,gap);
      }
    }
    const HWND w = state.windows[i];
    WINDOWPLACEMENT saved{};
    saved.length = sizeof(saved);
    bool applied = false;
    if (!IsHungAppWindow(w) && GetWindowPlacement(w, &saved)) {
      auto placement = saved;
      OffsetRect(&rect, info.rcMonitor.left-info.rcWork.left,
                 info.rcMonitor.top-info.rcWork.top);
      placement.rcNormalPosition = rect;
      placement.showCmd = SW_SHOWNOACTIVATE;
      placement.flags = 0;
      applied = SetWindowPlacement(w, &placement) != FALSE;
    }
    if (!applied) {
      for (size_t j = previous.size(); j > 0; --j)
        SetWindowPlacement(state.windows[j-1], &previous[j-1]);
      return -1;
    }
    previous.push_back(saved);
    if (layout == "one-window") return 1;
  }
  return count;
}
