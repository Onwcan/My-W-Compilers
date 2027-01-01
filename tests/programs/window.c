// A program with a window, and everything that window.rc puts into it. Nothing appears on the
// screen: the window stays hidden, and the results go to a file, because there is no console.
#include <windows.h>
#include <commctrl.h>
#include <shlwapi.h>
#include "check.h"

static const wchar_t TITLE[] = L"\x011F\x6D4B \xD83D\xDE00";

static LRESULT CALLBACK on_message(HWND window, UINT message, WPARAM w, LPARAM l) {
    if (message == WM_APP) DestroyWindow(window);
    else if (message == WM_DESTROY) PostQuitMessage(42);
    else return DefWindowProcW(window, message, w, l);
    return 0;
}

// The color in the middle of the program's icon. 0: there is none.
static COLORREF icon_color(HINSTANCE program) {
    HICON icon = LoadImageW(program, MAKEINTRESOURCEW(1), IMAGE_ICON, 16, 16, 0);
    HDC screen = GetDC(NULL), memory = CreateCompatibleDC(screen);
    HBITMAP bitmap = CreateCompatibleBitmap(screen, 16, 16);
    HGDIOBJ old = SelectObject(memory, bitmap);
    COLORREF color = 0;
    if (icon && DrawIconEx(memory, 0, 0, icon, 16, 16, 0, NULL, DI_NORMAL)) color = GetPixel(memory, 8, 8);
    SelectObject(memory, old);
    DeleteObject(bitmap);
    DeleteDC(memory);
    ReleaseDC(NULL, screen);
    if (icon) DestroyIcon(icon);
    return color;
}

static int has_product_name(const wchar_t *name) {
    static char data[4096];
    wchar_t path[MAX_PATH], *found = NULL;
    UINT length = 0;
    GetModuleFileNameW(NULL, path, MAX_PATH);
    return GetFileVersionInfoW(path, 0, sizeof data, data) &&
           VerQueryValueW(data, L"\\StringFileInfo\\040904b0\\ProductName", (void **)&found, &length) && !lstrcmpW(found, name);
}

int WINAPI WinMain(HINSTANCE program, HINSTANCE before, LPSTR arguments, int show) {
    (void)before;
    (void)show;
    if (!freopen("window.txt", "w", stdout)) return 1;
    check("no console", GetConsoleWindow() == NULL);
    check("arguments", !lstrcmpA(arguments, "one two"));

    WNDCLASSW kind = {.lpfnWndProc = on_message, .hInstance = program, .lpszClassName = L"mywc test"};
    RegisterClassW(&kind);
    HWND window = CreateWindowExW(0, L"mywc test", TITLE, WS_OVERLAPPEDWINDOW, 0, 0, 200, 100, NULL, NULL, program, NULL);
    wchar_t title[20] = L"";
    GetWindowTextW(window, title, 20);
    check("a window with a title", window && !lstrcmpW(title, TITLE));
    PostMessageW(window, WM_APP, 0, 0);
    MSG message = {0};
    while (GetMessageW(&message, NULL, 0, 0) > 0) DispatchMessageW(&message);
    check("its messages", message.message == WM_QUIT && message.wParam == 42);

    check("the icon", icon_color(program) == RGB(0, 128, 255));
    check("version information", has_product_name(L"Window test"));
    wchar_t text[40] = L"";
    LoadStringW(program, 1, text, 40);
    check("a text from the resources", !lstrcmpW(text, L"text \x011F"));
    // Two things that only the manifest turns on.
    check("the manifest: sharp on every screen", IsProcessDPIAware());
    HWND button = CreateWindowExW(0, WC_BUTTONW, L"", 0, 0, 0, 9, 9, GetDesktopWindow(), NULL, program, NULL);
    DLLVERSIONINFO version = {.cbSize = sizeof version};
    DLLGETVERSIONPROC get = (DLLGETVERSIONPROC)(void *)GetProcAddress(GetModuleHandleW(L"comctl32.dll"), "DllGetVersion");
    InitCommonControls();
    check("the manifest: today's buttons", button && get && get(&version) == S_OK && version.dwMajorVersion == 6);
    return failed;
}
