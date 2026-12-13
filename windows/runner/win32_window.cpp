#include "win32_window.h"

#include <dwmapi.h>
#include <flutter_windows.h>

#include <cstdint>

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

constexpr const wchar_t kWindowClassName[] = L"FLUTTER_RUNNER_WIN32_WINDOW";

/// Registry key for app theme preference.
///
/// A value of 0 indicates apps should use dark mode. A non-zero or missing
/// value indicates apps should use light mode.
constexpr const wchar_t kGetPreferredBrightnessRegKey[] =
  L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize";
constexpr const wchar_t kGetPreferredBrightnessRegValue[] = L"AppsUseLightTheme";

/// ウィンドウ位置・サイズ・最大化状態の保存先レジストリキー（HKCU）
constexpr const wchar_t kWindowStateRegKey[] =
    L"Software\\com.simpleaudio\\StepTune\\WindowState";
constexpr LONG kMinSavedWindowWidth = 360;
constexpr LONG kMinSavedWindowHeight = 480;

// DWORDと符号付き32bit整数(LONG)をビット保持で相互変換し、マルチモニタの負座標を扱う
DWORD LongToRegDword(LONG value) {
  return static_cast<DWORD>(static_cast<int32_t>(value));
}

LONG RegDwordToLong(DWORD value) {
  return static_cast<LONG>(static_cast<int32_t>(value));
}

bool ReadRegDword(HKEY key, const wchar_t* value_name, DWORD* out_value) {
  DWORD type = 0;
  DWORD size = sizeof(DWORD);
  const LSTATUS status = RegQueryValueExW(
      key, value_name, nullptr, &type, reinterpret_cast<LPBYTE>(out_value), &size);
  return status == ERROR_SUCCESS && type == REG_DWORD && size == sizeof(DWORD);
}

void WriteRegDword(HKEY key, const wchar_t* value_name, DWORD value) {
  RegSetValueExW(key, value_name, 0, REG_DWORD,
                 reinterpret_cast<const BYTE*>(&value), sizeof(DWORD));
}

// The number of Win32Window objects that currently exist.
static int g_active_window_count = 0;

using EnableNonClientDpiScaling = BOOL __stdcall(HWND hwnd);

// Scale helper to convert logical scaler values to physical using passed in
// scale factor
int Scale(int source, double scale_factor) {
  return static_cast<int>(source * scale_factor);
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
};

WindowClassRegistrar* WindowClassRegistrar::instance_ = nullptr;

const wchar_t* WindowClassRegistrar::GetWindowClass() {
  if (!class_registered_) {
    const HINSTANCE instance = GetModuleHandle(nullptr);
    WNDCLASSEXW window_class{};
    window_class.cbSize = sizeof(WNDCLASSEXW);
    window_class.style = CS_HREDRAW | CS_VREDRAW;
    window_class.lpfnWndProc = Win32Window::WndProc;
    window_class.cbClsExtra = 0;
    window_class.cbWndExtra = 0;
    window_class.hInstance = instance;
    window_class.hIcon = static_cast<HICON>(LoadImageW(
        instance, MAKEINTRESOURCEW(IDI_APP_ICON), IMAGE_ICON,
        GetSystemMetrics(SM_CXICON), GetSystemMetrics(SM_CYICON),
        LR_DEFAULTCOLOR | LR_SHARED));
    window_class.hIconSm = static_cast<HICON>(LoadImageW(
        instance, MAKEINTRESOURCEW(IDI_APP_ICON), IMAGE_ICON,
        GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON),
        LR_DEFAULTCOLOR | LR_SHARED));
    window_class.hCursor = LoadCursor(nullptr, IDC_ARROW);
    window_class.hbrBackground = 0;
    window_class.lpszMenuName = nullptr;
    window_class.lpszClassName = kWindowClassName;
    RegisterClassExW(&window_class);
    class_registered_ = true;
  }
  return kWindowClassName;
}

void WindowClassRegistrar::UnregisterWindowClass() {
  UnregisterClass(kWindowClassName, nullptr);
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

  RECT saved_rect{};
  bool saved_maximized = false;
  const bool has_saved =
      LoadSavedWindowPlacement(&saved_rect, &saved_maximized);
  restore_maximized_ = has_saved && saved_maximized;

  int initial_x = 0;
  int initial_y = 0;
  int initial_width = 0;
  int initial_height = 0;

  if (has_saved) {
    initial_x = static_cast<int>(saved_rect.left);
    initial_y = static_cast<int>(saved_rect.top);
    initial_width = static_cast<int>(saved_rect.right - saved_rect.left);
    initial_height = static_cast<int>(saved_rect.bottom - saved_rect.top);
  } else {
    const POINT target_point = {static_cast<LONG>(origin.x),
                                static_cast<LONG>(origin.y)};
    HMONITOR monitor = MonitorFromPoint(target_point, MONITOR_DEFAULTTONEAREST);
    UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
    double scale_factor = dpi / 96.0;
    initial_x = Scale(origin.x, scale_factor);
    initial_y = Scale(origin.y, scale_factor);
    initial_width = Scale(size.width, scale_factor);
    initial_height = Scale(size.height, scale_factor);
  }

  HWND window = CreateWindow(
      window_class, title.c_str(), WS_OVERLAPPEDWINDOW,
      initial_x, initial_y, initial_width, initial_height,
      nullptr, nullptr, GetModuleHandle(nullptr), this);

  if (!window) {
    return false;
  }

  // タスクバーおよびタイトルバーにマルチ解像度アイコンを明示適用する
  const HINSTANCE instance = GetModuleHandle(nullptr);
  big_icon_ = static_cast<HICON>(LoadImageW(
      instance, MAKEINTRESOURCEW(IDI_APP_ICON), IMAGE_ICON,
      GetSystemMetrics(SM_CXICON), GetSystemMetrics(SM_CYICON),
      LR_DEFAULTCOLOR));
  if (big_icon_ != nullptr) {
    ::SendMessageW(window, WM_SETICON, ICON_BIG,
                   reinterpret_cast<LPARAM>(big_icon_));
  }
  small_icon_ = static_cast<HICON>(LoadImageW(
      instance, MAKEINTRESOURCEW(IDI_APP_ICON), IMAGE_ICON,
      GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON),
      LR_DEFAULTCOLOR));
  if (small_icon_ != nullptr) {
    ::SendMessageW(window, WM_SETICON, ICON_SMALL,
                   reinterpret_cast<LPARAM>(small_icon_));
  }

  if (has_saved) {
    // 非表示(SW_HIDE)のまま通常矩形だけ反映し、DPI二重スケーリングを防ぎつつ初回描画後にShow()する
    WINDOWPLACEMENT wp{};
    wp.length = sizeof(WINDOWPLACEMENT);
    wp.showCmd = SW_HIDE;
    wp.rcNormalPosition = saved_rect;
    SetWindowPlacement(window, &wp);
  }

  UpdateTheme(window);

  return OnCreate();
}

bool Win32Window::Show() {
  const int show_cmd = restore_maximized_ ? SW_SHOWMAXIMIZED : SW_SHOWNORMAL;
  restore_maximized_ = false;
  return ShowWindow(window_handle_, show_cmd);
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
    case WM_EXITSIZEMOVE:
      SaveWindowPlacement(hwnd);
      return 0;

    case WM_CLOSE:
      SaveWindowPlacement(hwnd);
      break;

    case WM_DESTROY:
      if (window_handle_ != nullptr && IsWindowVisible(window_handle_)) {
        SaveWindowPlacement(window_handle_);
      }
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
      RECT rect = GetClientArea();
      if (child_content_ != nullptr) {
        // Size and position the child window.
        MoveWindow(child_content_, rect.left, rect.top, rect.right - rect.left,
                   rect.bottom - rect.top, TRUE);
      }
      if (IsWindowVisible(hwnd) &&
          (wparam == SIZE_MAXIMIZED || wparam == SIZE_RESTORED)) {
        SaveWindowPlacement(hwnd);
      }
      return 0;
    }

    case WM_ACTIVATE:
      if (child_content_ != nullptr) {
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
  if (big_icon_ != nullptr) {
    ::DestroyIcon(big_icon_);
    big_icon_ = nullptr;
  }
  if (small_icon_ != nullptr) {
    ::DestroyIcon(small_icon_);
    small_icon_ = nullptr;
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
  child_content_ = content;
  SetParent(content, window_handle_);
  RECT frame = GetClientArea();

  MoveWindow(content, frame.left, frame.top, frame.right - frame.left,
             frame.bottom - frame.top, true);

  SetFocus(child_content_);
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
  DWORD light_mode;
  DWORD light_mode_size = sizeof(light_mode);
  LSTATUS result = RegGetValue(HKEY_CURRENT_USER, kGetPreferredBrightnessRegKey,
                               kGetPreferredBrightnessRegValue,
                               RRF_RT_REG_DWORD, nullptr, &light_mode,
                               &light_mode_size);

  if (result == ERROR_SUCCESS) {
    BOOL enable_dark_mode = light_mode == 0;
    DwmSetWindowAttribute(window, DWMWA_USE_IMMERSIVE_DARK_MODE,
                          &enable_dark_mode, sizeof(enable_dark_mode));
  }
}

bool Win32Window::LoadSavedWindowPlacement(RECT* out_rect,
                                           bool* out_maximized) {
  if (out_rect == nullptr || out_maximized == nullptr) {
    return false;
  }

  HKEY key = nullptr;
  if (RegOpenKeyExW(HKEY_CURRENT_USER, kWindowStateRegKey, 0, KEY_READ, &key) !=
      ERROR_SUCCESS) {
    return false;
  }

  DWORD has_state = 0;
  DWORD left_dw = 0;
  DWORD top_dw = 0;
  DWORD right_dw = 0;
  DWORD bottom_dw = 0;
  DWORD maximized_dw = 0;

  const bool valid =
      ReadRegDword(key, L"HasState", &has_state) && has_state == 1 &&
      ReadRegDword(key, L"Left", &left_dw) &&
      ReadRegDword(key, L"Top", &top_dw) &&
      ReadRegDword(key, L"Right", &right_dw) &&
      ReadRegDword(key, L"Bottom", &bottom_dw);
  if (!ReadRegDword(key, L"Maximized", &maximized_dw)) {
    maximized_dw = 0;
  }
  RegCloseKey(key);

  if (!valid) {
    return false;
  }

  RECT rc{
      RegDwordToLong(left_dw),
      RegDwordToLong(top_dw),
      RegDwordToLong(right_dw),
      RegDwordToLong(bottom_dw),
  };

  LONG width = rc.right - rc.left;
  LONG height = rc.bottom - rc.top;
  if (width < kMinSavedWindowWidth || height < kMinSavedWindowHeight) {
    return false;
  }

  // モニタ切断等で画面外に配置されないよう現在接続中のディスプレイ領域へ検証・クランプする
  HMONITOR monitor = MonitorFromRect(&rc, MONITOR_DEFAULTTONULL);
  if (monitor == nullptr) {
    monitor = MonitorFromRect(&rc, MONITOR_DEFAULTTONEAREST);
    MONITORINFO mi{};
    mi.cbSize = sizeof(MONITORINFO);
    if (monitor != nullptr && GetMonitorInfoW(monitor, &mi)) {
      const LONG work_width = mi.rcWork.right - mi.rcWork.left;
      const LONG work_height = mi.rcWork.bottom - mi.rcWork.top;
      if (width > work_width) width = work_width;
      if (height > work_height) height = work_height;

      if (rc.left < mi.rcWork.left) rc.left = mi.rcWork.left;
      if (rc.left + width > mi.rcWork.right) rc.left = mi.rcWork.right - width;
      if (rc.top < mi.rcWork.top) rc.top = mi.rcWork.top;
      if (rc.top + height > mi.rcWork.bottom) {
        rc.top = mi.rcWork.bottom - height;
      }
      rc.right = rc.left + width;
      rc.bottom = rc.top + height;
    }
  }

  *out_rect = rc;
  *out_maximized = (maximized_dw != 0);
  return true;
}

void Win32Window::SaveWindowPlacement(HWND const window) {
  if (window == nullptr || !IsWindow(window)) {
    return;
  }

  WINDOWPLACEMENT wp{};
  wp.length = sizeof(WINDOWPLACEMENT);
  if (!GetWindowPlacement(window, &wp)) {
    return;
  }

  const LONG width = wp.rcNormalPosition.right - wp.rcNormalPosition.left;
  const LONG height = wp.rcNormalPosition.bottom - wp.rcNormalPosition.top;
  if (width < kMinSavedWindowWidth || height < kMinSavedWindowHeight) {
    return;
  }

  const bool is_maximized =
      (wp.showCmd == SW_SHOWMAXIMIZED) ||
      ((wp.flags & WPF_RESTORETOMAXIMIZED) != 0);

  HKEY key = nullptr;
  if (RegCreateKeyExW(HKEY_CURRENT_USER, kWindowStateRegKey, 0, nullptr,
                      REG_OPTION_NON_VOLATILE, KEY_WRITE, nullptr, &key,
                      nullptr) != ERROR_SUCCESS) {
    return;
  }

  WriteRegDword(key, L"Left", LongToRegDword(wp.rcNormalPosition.left));
  WriteRegDword(key, L"Top", LongToRegDword(wp.rcNormalPosition.top));
  WriteRegDword(key, L"Right", LongToRegDword(wp.rcNormalPosition.right));
  WriteRegDword(key, L"Bottom", LongToRegDword(wp.rcNormalPosition.bottom));
  WriteRegDword(key, L"Maximized", is_maximized ? 1u : 0u);
  WriteRegDword(key, L"HasState", 1u);
  RegCloseKey(key);
}
