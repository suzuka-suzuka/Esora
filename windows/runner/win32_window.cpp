#include "win32_window.h"

#include <commctrl.h>
#include <dwmapi.h>
#include <flutter_windows.h>
#include <windowsx.h>

#include <algorithm>

#include "resource.h"

namespace {

/// Window attribute that enables dark mode window decorations.
///
/// Redefined in case the developer's machine has a Windows SDK older than
/// version 10.0.22000.0.
/// See: https://docs.microsoft.com/windows/win32/api/dwmapi/ne-dwmapi-dwmwindowattribute
#ifndef DWMWA_USE_IMMERSIVE_DARK_MODE
#define DWMWA_USE_IMMERSIVE_DARK_MODE 20
#endif

#ifndef DWMWA_BORDER_COLOR
#define DWMWA_BORDER_COLOR 34
#endif

#ifndef DWMWA_CAPTION_COLOR
#define DWMWA_CAPTION_COLOR 35
#endif

constexpr const wchar_t kWindowClassName[] = L"FLUTTER_RUNNER_WIN32_WINDOW";
constexpr UINT_PTR kChildSubclassId = 1;

// The number of Win32Window objects that currently exist.
static int g_active_window_count = 0;

using EnableNonClientDpiScaling = BOOL __stdcall(HWND hwnd);

// Scale helper to convert logical scaler values to physical using passed in
// scale factor
int Scale(int source, double scale_factor) {
  return static_cast<int>(source * scale_factor);
}

UINT GetWindowDpi(HWND hwnd) {
  HMONITOR monitor = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
  UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
  return dpi > 0 ? dpi : 96;
}

int GetSystemMetricsForDpiCompat(int index, UINT dpi) {
  using GetSystemMetricsForDpiFn = int(WINAPI*)(int, UINT);
  static auto fn = reinterpret_cast<GetSystemMetricsForDpiFn>(GetProcAddress(
      GetModuleHandleW(L"user32.dll"), "GetSystemMetricsForDpi"));
  if (fn != nullptr) {
    return fn(index, dpi);
  }
  return MulDiv(GetSystemMetrics(index), static_cast<int>(dpi), 96);
}

int GetTopResizeHitHeight(HWND hwnd) {
  UINT dpi = GetWindowDpi(hwnd);
  int border_y = GetSystemMetricsForDpiCompat(SM_CYFRAME, dpi) +
                 GetSystemMetricsForDpiCompat(SM_CXPADDEDBORDER, dpi);
  return (std::max)(4, border_y - 2);
}

// Copy only the Flutter view. UpdateLayeredWindow takes its own copy of the
// pixels, so no bitmap or drawing context has to outlive this call.
bool CopyViewToPreview(HWND view, HWND preview, POINT origin, SIZE size) {
  HDC source = GetDC(view);
  if (!source) {
    return false;
  }
  HDC buffer = CreateCompatibleDC(source);
  HBITMAP bitmap = CreateCompatibleBitmap(source, size.cx, size.cy);
  ReleaseDC(view, source);
  HGDIOBJ previous = buffer && bitmap ? SelectObject(buffer, bitmap) : nullptr;
  POINT zero{};
  const bool copied =
      previous &&
      PrintWindow(view, buffer, PW_CLIENTONLY | PW_RENDERFULLCONTENT) &&
      UpdateLayeredWindow(preview, nullptr, &origin, &size, buffer, &zero, 0,
                          nullptr, ULW_OPAQUE);
  if (previous) {
    SelectObject(buffer, previous);
  }
  if (bitmap) {
    DeleteObject(bitmap);
  }
  if (buffer) {
    DeleteDC(buffer);
  }
  return copied;
}

// Dynamically loads the |EnableNonClientDpiScaling| from the User32 module.
// This API is only needed for PerMonitor V1 awareness mode.
void EnableFullDpiSupportIfAvailable(HWND hwnd) {
  HMODULE user32_module = LoadLibraryA("User32.dll");
  if (!user32_module) {
    return;
  }
  auto enable_non_client_dpi_scaling =
      reinterpret_cast<EnableNonClientDpiScaling*>(
          GetProcAddress(user32_module, "EnableNonClientDpiScaling"));
  if (enable_non_client_dpi_scaling != nullptr) {
    enable_non_client_dpi_scaling(hwnd);
  }
  FreeLibrary(user32_module);
}

}  // namespace

// Manages the Win32Window's window class registration.
class WindowClassRegistrar {
 public:
  ~WindowClassRegistrar() = default;

  // Returns the singleton registrar instance.
  static WindowClassRegistrar* GetInstance() {
    if (!instance_) {
      instance_ = new WindowClassRegistrar();
    }
    return instance_;
  }

  // Returns the name of the window class, registering the class if it hasn't
  // previously been registered.
  const wchar_t* GetWindowClass();

  // Unregisters the window class. Should only be called if there are no
  // instances of the window.
  void UnregisterWindowClass();

 private:
  WindowClassRegistrar() = default;

  static WindowClassRegistrar* instance_;

  bool class_registered_ = false;
  HBRUSH background_brush_ = nullptr;
};

WindowClassRegistrar* WindowClassRegistrar::instance_ = nullptr;

const wchar_t* WindowClassRegistrar::GetWindowClass() {
  if (!class_registered_) {
    // Match Palette.background (#13152C) to avoid a white flash on startup/resize.
    background_brush_ = CreateSolidBrush(RGB(0x13, 0x15, 0x2C));
    WNDCLASS window_class{};
    window_class.hCursor = LoadCursor(nullptr, IDC_ARROW);
    window_class.lpszClassName = kWindowClassName;
    window_class.style = CS_HREDRAW | CS_VREDRAW;
    window_class.cbClsExtra = 0;
    window_class.cbWndExtra = 0;
    window_class.hInstance = GetModuleHandle(nullptr);
    window_class.hIcon =
        LoadIcon(window_class.hInstance, MAKEINTRESOURCE(IDI_APP_ICON));
    window_class.hbrBackground = background_brush_;
    window_class.lpszMenuName = nullptr;
    window_class.lpfnWndProc = Win32Window::WndProc;
    RegisterClass(&window_class);
    class_registered_ = true;
  }
  return kWindowClassName;
}

void WindowClassRegistrar::UnregisterWindowClass() {
  UnregisterClass(kWindowClassName, nullptr);
  if (background_brush_ != nullptr) {
    DeleteObject(background_brush_);
    background_brush_ = nullptr;
  }
  class_registered_ = false;
}

Win32Window::Win32Window() {
  ++g_active_window_count;
}

Win32Window::~Win32Window() {
  --g_active_window_count;
  Destroy();
}

bool Win32Window::Create(const std::wstring& title,
                         const Point& origin,
                         const Size& size) {
  Destroy();

  const wchar_t* window_class =
      WindowClassRegistrar::GetInstance()->GetWindowClass();

  const POINT target_point = {static_cast<LONG>(origin.x),
                              static_cast<LONG>(origin.y)};
  HMONITOR monitor = MonitorFromPoint(target_point, MONITOR_DEFAULTTONEAREST);
  UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
  double scale_factor = dpi / 96.0;

  // Keep the parent background brush off the Flutter view during resize.
  HWND window = CreateWindow(
      window_class, title.c_str(), WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN,
      Scale(origin.x, scale_factor), Scale(origin.y, scale_factor),
      Scale(size.width, scale_factor), Scale(size.height, scale_factor),
      nullptr, nullptr, GetModuleHandle(nullptr), this);

  if (!window) {
    return false;
  }

  UpdateTheme(window);

  // Preserve DWM drop shadow and Windows 11 rounded corners when using a
  // custom client-drawn title bar via WM_NCCALCSIZE.
  const MARGINS shadow_margins = {0, 0, 0, 1};
  DwmExtendFrameIntoClientArea(window, &shadow_margins);

  // Apply WM_NCCALCSIZE immediately so GetClientArea() in OnCreate() reflects
  // the full borderless client area.
  SetWindowPos(window, nullptr, 0, 0, 0, 0,
               SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER |
                   SWP_NOACTIVATE);

  return OnCreate();
}

bool Win32Window::Show() {
  return ShowWindow(window_handle_, SW_SHOWNORMAL);
}

bool Win32Window::BeginResizePreview() {
  HWND host = window_handle_;
  RECT bounds{};
  if (resize_preview_ || !child_content_ || IsIconic(host) ||
      GetForegroundWindow() != host ||
      !GetWindowRect(child_content_, &bounds) || IsRectEmpty(&bounds)) {
    return false;
  }

  // An owned window would be cloaked with its owner. Keep this surface just
  // behind Esora so it cannot cover other windows in front of the app.
  const SIZE size{bounds.right - bounds.left, bounds.bottom - bounds.top};
  HWND preview = CreateWindowEx(
      WS_EX_LAYERED | WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW, L"STATIC", L"",
      WS_POPUP | SS_NOTIFY, bounds.left, bounds.top, size.cx, size.cy, nullptr,
      nullptr, GetModuleHandle(nullptr), nullptr);
  if (!preview) {
    return false;
  }
  const BOOL on = TRUE;
  DwmSetWindowAttribute(preview, DWMWA_TRANSITIONS_FORCEDISABLED, &on,
                        sizeof(on));
  // Arm a fallback before cloaking the host in case Flutter stops presenting.
  const UINT_PTR timer = reinterpret_cast<UINT_PTR>(preview);
  if (!CopyViewToPreview(child_content_, preview, {bounds.left, bounds.top},
                         size) ||
      !SetWindowPos(
          preview, host, 0, 0, 0, 0,
          SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_SHOWWINDOW) ||
      !SetTimer(host, timer, 500, nullptr) ||
      FAILED(DwmSetWindowAttribute(host, DWMWA_CLOAK, &on, sizeof(on)))) {
    KillTimer(host, timer);
    DestroyWindow(preview);
    return false;
  }
  resize_preview_ = preview;
  DwmSetWindowAttribute(host, DWMWA_TRANSITIONS_FORCEDISABLED, &on, sizeof(on));
  return true;
}

void Win32Window::EndResizePreview() {
  if (!resize_preview_) {
    return;
  }
  const BOOL off = FALSE;
  KillTimer(window_handle_, reinterpret_cast<UINT_PTR>(resize_preview_));
  DwmSetWindowAttribute(window_handle_, DWMWA_CLOAK, &off, sizeof(off));
  DwmSetWindowAttribute(window_handle_, DWMWA_TRANSITIONS_FORCEDISABLED, &off,
                        sizeof(off));
  DestroyWindow(resize_preview_);
  resize_preview_ = nullptr;
}

// static
LRESULT CALLBACK Win32Window::WndProc(HWND const window,
                                      UINT const message,
                                      WPARAM const wparam,
                                      LPARAM const lparam) noexcept {
  if (message == WM_NCCREATE) {
    auto window_struct = reinterpret_cast<CREATESTRUCT*>(lparam);
    SetWindowLongPtr(window, GWLP_USERDATA,
                     reinterpret_cast<LONG_PTR>(window_struct->lpCreateParams));

    auto that = static_cast<Win32Window*>(window_struct->lpCreateParams);
    EnableFullDpiSupportIfAvailable(window);
    that->window_handle_ = window;
  } else if (Win32Window* that = GetThisFromHandle(window)) {
    return that->MessageHandler(window, message, wparam, lparam);
  }

  return DefWindowProc(window, message, wparam, lparam);
}

LRESULT
Win32Window::MessageHandler(HWND hwnd,
                            UINT const message,
                            WPARAM const wparam,
                            LPARAM const lparam) noexcept {
  switch (message) {
    case WM_TIMER:
      if (resize_preview_ &&
          wparam == reinterpret_cast<UINT_PTR>(resize_preview_)) {
        EndResizePreview();
        return 0;
      }
      break;

    case WM_NCCALCSIZE: {
      if (wparam == TRUE) {
        auto* params = reinterpret_cast<NCCALCSIZE_PARAMS*>(lparam);
        const LONG original_top = params->rgrc[0].top;
        const LRESULT def_result =
            DefWindowProc(hwnd, message, wparam, lparam);
        if (def_result != 0) {
          return def_result;
        }
        if (IsZoomed(hwnd)) {
          UINT dpi = GetWindowDpi(hwnd);
          int frame_y = GetSystemMetricsForDpiCompat(SM_CYFRAME, dpi) +
                        GetSystemMetricsForDpiCompat(SM_CXPADDEDBORDER, dpi);
          params->rgrc[0].top = original_top + frame_y;
        } else {
          params->rgrc[0].top = original_top;
        }
        return 0;
      }
      break;
    }

    case WM_NCHITTEST: {
      LRESULT hit = DefWindowProc(hwnd, message, wparam, lparam);
      if (hit == HTCLIENT && !IsZoomed(hwnd)) {
        POINT pt = {GET_X_LPARAM(lparam), GET_Y_LPARAM(lparam)};
        RECT win_rect{};
        if (GetWindowRect(hwnd, &win_rect)) {
          UINT dpi = GetWindowDpi(hwnd);
          int border_x = GetSystemMetricsForDpiCompat(SM_CXFRAME, dpi) +
                         GetSystemMetricsForDpiCompat(SM_CXPADDEDBORDER, dpi);
          int hit_band = GetTopResizeHitHeight(hwnd);
          if (pt.y >= win_rect.top && pt.y < win_rect.top + hit_band) {
            if (pt.x < win_rect.left + border_x * 2) {
              return HTTOPLEFT;
            }
            if (pt.x >= win_rect.right - border_x * 2) {
              return HTTOPRIGHT;
            }
            return HTTOP;
          }
        }
      }
      return hit;
    }

    case WM_DESTROY:
      EndResizePreview();
      window_handle_ = nullptr;
      Destroy();
      if (quit_on_close_) {
        PostQuitMessage(0);
      }
      return 0;

    case WM_DPICHANGED: {
      auto newRectSize = reinterpret_cast<RECT*>(lparam);
      LONG newWidth = newRectSize->right - newRectSize->left;
      LONG newHeight = newRectSize->bottom - newRectSize->top;

      SetWindowPos(hwnd, nullptr, newRectSize->left, newRectSize->top, newWidth,
                   newHeight, SWP_NOZORDER | SWP_NOACTIVATE);

      return 0;
    }
    case WM_SIZE: {
      if (wparam == SIZE_MINIMIZED) {
        EndResizePreview();
      }
      RECT rect = GetClientArea();
      if (child_content_ != nullptr) {
        // Size and position the child window.
        MoveWindow(child_content_, rect.left, rect.top, rect.right - rect.left,
                   rect.bottom - rect.top, TRUE);
      }
      return 0;
    }

    case WM_ACTIVATE:
      if (LOWORD(wparam) == WA_INACTIVE) {
        EndResizePreview();
      } else if (child_content_ != nullptr) {
        SetFocus(child_content_);
      }
      return 0;

    case WM_DWMCOLORIZATIONCOLORCHANGED:
      UpdateTheme(hwnd);
      return 0;
  }

  return DefWindowProc(window_handle_, message, wparam, lparam);
}

void Win32Window::Destroy() {
  OnDestroy();

  if (window_handle_) {
    DestroyWindow(window_handle_);
    window_handle_ = nullptr;
  }
  if (g_active_window_count == 0) {
    WindowClassRegistrar::GetInstance()->UnregisterWindowClass();
  }
}

Win32Window* Win32Window::GetThisFromHandle(HWND const window) noexcept {
  return reinterpret_cast<Win32Window*>(
      GetWindowLongPtr(window, GWLP_USERDATA));
}

void Win32Window::SetChildContent(HWND content) {
  if (child_content_ != nullptr) {
    RemoveWindowSubclass(child_content_, ChildSubclassProc, kChildSubclassId);
  }
  child_content_ = content;
  if (content == nullptr) {
    return;
  }
  SetParent(content, window_handle_);
  SetWindowSubclass(content, ChildSubclassProc, kChildSubclassId,
                    reinterpret_cast<DWORD_PTR>(this));
  RECT frame = GetClientArea();

  MoveWindow(content, frame.left, frame.top, frame.right - frame.left,
             frame.bottom - frame.top, true);

  SetFocus(child_content_);
}

// static
LRESULT CALLBACK Win32Window::ChildSubclassProc(HWND hwnd,
                                                UINT message,
                                                WPARAM wparam,
                                                LPARAM lparam,
                                                UINT_PTR subclass_id,
                                                DWORD_PTR ref_data) noexcept {
  if (message == WM_NCDESTROY) {
    RemoveWindowSubclass(hwnd, ChildSubclassProc, subclass_id);
  } else if (message == WM_NCHITTEST) {
    auto* parent = reinterpret_cast<Win32Window*>(ref_data);
    HWND top_hwnd = parent ? parent->GetHandle() : nullptr;
    if (top_hwnd != nullptr && !IsZoomed(top_hwnd)) {
      POINT pt = {GET_X_LPARAM(lparam), GET_Y_LPARAM(lparam)};
      RECT win_rect{};
      if (GetWindowRect(top_hwnd, &win_rect)) {
        int hit_band = GetTopResizeHitHeight(top_hwnd);
        if (pt.y >= win_rect.top && pt.y < win_rect.top + hit_band) {
          return HTTRANSPARENT;
        }
      }
    }
  }
  return DefSubclassProc(hwnd, message, wparam, lparam);
}

RECT Win32Window::GetClientArea() {
  RECT frame;
  GetClientRect(window_handle_, &frame);
  return frame;
}

HWND Win32Window::GetHandle() {
  return window_handle_;
}

void Win32Window::SetQuitOnClose(bool quit_on_close) {
  quit_on_close_ = quit_on_close;
}

bool Win32Window::OnCreate() {
  // No-op; provided for subclasses.
  return true;
}

void Win32Window::OnDestroy() {
  // No-op; provided for subclasses.
}

void Win32Window::UpdateTheme(HWND const window) {
  // Esora always uses a dark palette regardless of Windows light/dark theme.
  const BOOL enable_dark_mode = TRUE;
  DwmSetWindowAttribute(window, DWMWA_USE_IMMERSIVE_DARK_MODE,
                        &enable_dark_mode, sizeof(enable_dark_mode));

  // Match Palette.inset (#0E0F21) and Palette.border (#22253F) on Windows 11.
  const COLORREF caption_color = RGB(0x0E, 0x0F, 0x21);
  DwmSetWindowAttribute(window, DWMWA_CAPTION_COLOR, &caption_color,
                        sizeof(caption_color));
  const COLORREF border_color = RGB(0x22, 0x25, 0x3F);
  DwmSetWindowAttribute(window, DWMWA_BORDER_COLOR, &border_color,
                        sizeof(border_color));
}
