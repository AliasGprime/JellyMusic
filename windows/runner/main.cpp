#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "flutter_window.h"
#include "utils.h"

namespace {

constexpr wchar_t kTitle[] = L"JellyMusic";

// Une seule fenêtre JellyMusic : la relancer ramène celle qui est ouverte.
// Renvoie faux s'il faut s'arrêter là. [wait] : l'ancienne version est en
// train de se fermer après une mise à jour.
bool IsOnlyInstance(bool wait) {
  HANDLE mutex = ::CreateMutexW(nullptr, TRUE, L"Local\\JellyMusic-fenetre");
  if (mutex == nullptr || ::GetLastError() != ERROR_ALREADY_EXISTS) {
    return true;
  }
  if (wait) {
    DWORD result = ::WaitForSingleObject(mutex, 15000);
    return result == WAIT_OBJECT_0 || result == WAIT_ABANDONED;
  }
  HWND window = ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", kTitle);
  if (window == nullptr) {
    return true;
  }
  if (::IsIconic(window)) {
    ::ShowWindow(window, SW_RESTORE);
  }
  ::SetForegroundWindow(window);
  return false;
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  if (!IsOnlyInstance(::wcsstr(command_line, L"--apres-mise-a-jour") !=
                      nullptr)) {
    return EXIT_SUCCESS;
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(80, 60);
  Win32Window::Size size(1280, 800);
  if (!window.Create(kTitle, origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
