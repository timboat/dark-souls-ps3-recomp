// UnhollowedLauncher.exe -- the settings window for Unhollowed (Dark Souls native port) on Windows.
//
// The same look as the Demon's Souls port's launcher (dark, parchment text, gold rules, its own title bar),
// with what this port has today: the internal resolution (LD_RES_SCALE), the frame rate (DSR_60FPS: 60 or the
// original 30), fullscreen (DES_FULLSCREEN) and the GPU keep-warm (DSR_GPU_WARM). It saves them in launcher.ini
// next to PLAY.bat and starts PLAY.bat with them (DSR_LAUNCHER=1: no console prompts). The window hides while the
// game runs and comes back when it ends; a non-zero exit says where the log is.
//
// --play: no window, the saved settings.
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <windowsx.h>
#include <commctrl.h>
#include <shellapi.h>
#include <uxtheme.h>
#include <string>
#include <vector>
#include <set>
#include <algorithm>

#pragma comment(lib, "uxtheme.lib")

using std::wstring;

// ---------------------------------------------------------------------------------------------
// Settings
// ---------------------------------------------------------------------------------------------
static wstring g_root, g_ini;
static bool exists(const wstring& p) { return GetFileAttributesW(p.c_str()) != INVALID_FILE_ATTRIBUTES; }
static wstring at(const wchar_t* rel) { return g_root + L"\\" + rel; }

static bool find_root() {   // the launcher's own folder, else its parent: the one with PLAY.bat
    wchar_t buf[MAX_PATH];
    DWORD n = GetModuleFileNameW(nullptr, buf, MAX_PATH);
    if (!n || n >= MAX_PATH) return false;
    wstring dir(buf, n);
    for (int up = 0; up < 2; up++) {
        dir = dir.substr(0, dir.find_last_of(L"\\/"));
        if (exists(dir + L"\\PLAY.bat")) { g_root = dir; return true; }
    }
    return false;
}

// Internal resolution: LD_RES_SCALE steps the runtime takes (quarters 4, 5, 6, 8, 12, 16). Dark Souls draws a
// 1280x720 frame, so the labels say what the screen-sized targets become.
static const wchar_t* const RES_ENV[] = {nullptr, L"1.25", L"1.5", L"2", L"3", L"4"};
static const wchar_t* const RES_LABEL[] = {
    L"1x  -  1280 x 720 (original)", L"1.25x  -  1600 x 900", L"1.5x  -  1920 x 1080",
    L"2x  -  2560 x 1440", L"3x  -  3840 x 2160", L"4x  -  5120 x 2880"};
enum { RES_N = 6 };
static const wchar_t* const FPS_LABEL[] = {L"60 fps", L"30 fps (original)"};

struct Settings {
    int res = 0;            // RES_ENV index
    int fps60 = 1;          // 1 = 60, 0 = 30
    int fullscreen = 0;
    int gpu_warm = 1;       // LD_GPU_WARM=2: needed on a PC that powers off on GPU load steps
    int movies = 1;         // 0: DSR_MOVIES=0 (PLAY.bat skips the cutscene movies)
    int pic[8] = {0, 0, 2, 1, 0, 0, 0, 0};   // PICS: each picture option's choice (its def)
};
static Settings g_set;

// The picture options (the Picture window): libs/video/rsx_post_fx.h reads them on Windows (D3D12), the Metal
// backend on the Mac; the same names, values and defaults as the Demon's Souls launchers (its NOTES fix 217).
// vals[i] is what the game gets, nullptr = unset (off, or the game's own).
struct PicOpt {
    const wchar_t* ini; const wchar_t* label; const wchar_t* env;
    const wchar_t* names[6]; const wchar_t* vals[6]; int n, def; const wchar_t* tip;
};
static const PicOpt PICS[8] = {
    {L"pic_aa", L"Anti-aliasing", L"PS3_AA", {L"Off", L"FXAA", L"SMAA"}, {nullptr, L"fxaa", L"smaa"}, 3, 0,
     L"Smooths jagged edges after the frame is drawn. FXAA: cheapest, a little softer (Sharpen goes well with it). "
     L"SMAA: sharper on text and fine detail, a little more GPU work."},
    {L"pic_sharpen", L"Sharpen", L"PS3_SHARPEN", {L"Off", L"Light", L"Medium", L"Strong", L"Maximum"},
     {nullptr, L"0.25", L"0.50", L"0.75", L"1.00"}, 5, 0,
     L"Contrast-adaptive sharpening (AMD FidelityFX CAS): crisper detail without bright halos."},
    {L"pic_vibrance", L"Vibrance", L"PS3_VIBRANCE", {L"Much less", L"Less", L"Off", L"More", L"Much more"},
     {L"-0.50", L"-0.25", nullptr, L"0.25", L"0.50"}, 5, 2,
     L"More (or less) colour, mostly in dull colours, so skin and sky do not blow out."},
    {L"pic_contrast", L"Contrast", L"PS3_CONTRAST", {L"Lower", L"Off", L"Higher", L"Much higher"},
     {L"0.90", nullptr, L"1.10", L"1.20"}, 4, 1, L"Contrast around mid-grey."},
    {L"pic_grade", L"Colour grade", L"PS3_LUT_PRESET", {L"Off", L"Warm", L"Cool", L"Film", L"Vivid"},
     {nullptr, L"warm", L"cool", L"film", L"vivid"}, 5, 0,
     L"A built-in colour grade. Your own ReShade-style LUT (a 1024x32 PNG): set PS3_LUT=C:\\path\\lut.png in the "
     L"environment, with this Off."},
    {L"pic_vignette", L"Vignette", L"PS3_VIGNETTE", {L"Off", L"Light", L"Medium", L"Strong"},
     {nullptr, L"0.25", L"0.50", L"0.75"}, 4, 0, L"Darker corners."},
    {L"pic_grain", L"Film grain", L"PS3_GRAIN", {L"Off", L"Light", L"Medium", L"Strong"},
     {nullptr, L"0.25", L"0.50", L"0.75"}, 4, 0, L"Moving film grain."},
    {L"pic_aniso", L"Texture filtering", L"PS3_ANISO", {L"The game's", L"2x", L"4x", L"8x", L"16x"},
     {nullptr, L"2", L"4", L"8", L"16"}, 5, 0,
     L"Anisotropic filtering: sharper textures on floors and walls seen at a slant. The game's = what it asks for "
     L"(up to 16x on some textures). Higher costs a little GPU time."},
};

// Key bindings: launcher.ini [controls] <action>=<KEY>[+<KEY>] (no line = the default, empty = unbound). The game
// gets the ones that differ from the defaults as PAD_KEYS (deps/ps3recomp libs/input/cellPad.c s_kb: the same
// action names, defaults and key names, PAD_KEYMAP=souls); tools\kbm_icons.py draws the button icons from them.
struct Action { const wchar_t* name; const wchar_t* label; const wchar_t* def; };
static const Action ACTIONS[] = {
    {L"move_forward", L"Move forward", L"W"}, {L"move_back", L"Move back", L"S"},
    {L"move_left", L"Move left", L"A"}, {L"move_right", L"Move right", L"D"},
    {L"camera_up", L"Camera up", L"I"}, {L"camera_down", L"Camera down", L"K"},
    {L"camera_left", L"Camera left", L"J"}, {L"camera_right", L"Camera right", L"L"},
    {L"attack", L"Attack (R1)", L"LMB"}, {L"strong_attack", L"Strong attack (R2)", L"SHIFT"},
    {L"block", L"Block (L1)", L"RMB"}, {L"parry", L"Parry (L2)", L"CTRL"},
    {L"roll", L"Roll / back (Circle)", L"SPACE"}, {L"interact", L"Interact (Cross)", L"E"},
    {L"two_hand", L"Two-hand (Triangle)", L"F"}, {L"use_item", L"Use item (Square)", L"R"},
    {L"lock_on", L"Lock on (R3)", L"TAB+MMB"}, {L"l3", L"L3", L"C"},
    {L"dpad_up", L"D-pad up (spells)", L"UP"}, {L"dpad_down", L"D-pad down (items)", L"DOWN"},
    {L"dpad_left", L"D-pad left (left hand)", L"LEFT"}, {L"dpad_right", L"D-pad right (right hand)", L"RIGHT"},
    {L"start", L"Start (menu)", L"ENTER"}, {L"select", L"Select", L"BACK"},
};
enum { N_ACTIONS = (int)(sizeof ACTIONS / sizeof *ACTIONS) };
static wstring g_keys[N_ACTIONS][2];   // key names; "" = none

static void split_keys(const wstring& v, wstring out[2]) {
    out[0].clear(); out[1].clear();
    size_t plus = v.find(L'+');
    out[0] = v.substr(0, plus);
    if (plus != wstring::npos) out[1] = v.substr(plus + 1);
    if (out[0].empty()) { out[0] = out[1]; out[1].clear(); }
}
static wstring join_keys(const wstring k[2]) {
    if (k[0].empty()) return k[1];
    return k[1].empty() ? k[0] : k[0] + L"+" + k[1];
}
static void load_keys() {
    for (int a = 0; a < N_ACTIONS; ++a) {
        wchar_t buf[64];
        GetPrivateProfileStringW(L"controls", ACTIONS[a].name, L"\x7f", buf, 64, g_ini.c_str());
        split_keys(wcscmp(buf, L"\x7f") ? wstring(buf) : wstring(ACTIONS[a].def), g_keys[a]);
    }
}
static void save_keys() {
    for (int a = 0; a < N_ACTIONS; ++a)
        WritePrivateProfileStringW(L"controls", ACTIONS[a].name, join_keys(g_keys[a]).c_str(), g_ini.c_str());
}
static wstring pad_keys_env() {   // the actions that differ from the defaults
    wstring e;
    for (int a = 0; a < N_ACTIONS; ++a) {
        wstring v = join_keys(g_keys[a]);
        if (v != ACTIONS[a].def) e += wstring(ACTIONS[a].name) + L"=" + v + L";";
    }
    if (!e.empty()) e.pop_back();
    return e;
}

static int ini_int(const wchar_t* k, int def) { return (int)GetPrivateProfileIntW(L"launcher", k, def, g_ini.c_str()); }
static void ini_put(const wchar_t* k, int v) {
    WritePrivateProfileStringW(L"launcher", k, std::to_wstring(v).c_str(), g_ini.c_str());
}
static void load_settings() {
    g_set.res = std::clamp(ini_int(L"res", 0), 0, RES_N - 1);
    g_set.fps60 = ini_int(L"fps", 60) == 30 ? 0 : 1;
    g_set.fullscreen = ini_int(L"fullscreen", 0) ? 1 : 0;
    g_set.gpu_warm = ini_int(L"gpu_warm", 1) ? 1 : 0;
    g_set.movies = ini_int(L"movies", 1) ? 1 : 0;
    for (int i = 0; i < 8; i++) {   // the picture options: their value, back to the dropdown's choice
        const PicOpt& p = PICS[i];
        wchar_t buf[64];
        GetPrivateProfileStringW(L"launcher", p.ini, L"", buf, 64, g_ini.c_str());
        g_set.pic[i] = p.def;
        if (buf[0])
            for (int k = 0; k < p.n; k++)
                if (!_wcsicmp(buf, p.vals[k] ? p.vals[k] : L"off")) g_set.pic[i] = k;
    }
    load_keys();
}
static void save_settings() {
    ini_put(L"res", g_set.res);
    ini_put(L"fps", g_set.fps60 ? 60 : 30);
    ini_put(L"fullscreen", g_set.fullscreen);
    ini_put(L"gpu_warm", g_set.gpu_warm);
    ini_put(L"movies", g_set.movies);
    for (int i = 0; i < 8; i++) {
        const PicOpt& p = PICS[i];
        const int k = std::clamp(g_set.pic[i], 0, p.n - 1);
        WritePrivateProfileStringW(L"launcher", p.ini, p.vals[k] ? p.vals[k] : L"off", g_ini.c_str());
    }
}

static wstring exe_path() { return at(L"port\\build\\DarkSoulsRecomp.exe"); }
static wstring eboot_path() { return at(L"game\\PS3_GAME\\USRDIR\\EBOOT.elf"); }

// ---------------------------------------------------------------------------------------------
// Starting the game
// ---------------------------------------------------------------------------------------------
// The launcher's environment with the settings on top (sorted, as CreateProcess wants a block).
static wstring game_env(const Settings& s) {
    std::vector<wstring> vars;
    if (wchar_t* blk = GetEnvironmentStringsW()) {
        for (const wchar_t* p = blk; *p; p += wcslen(p) + 1) vars.emplace_back(p);
        FreeEnvironmentStringsW(blk);
    }
    auto set = [&](const wchar_t* name, const wchar_t* val) {
        const wstring key = wstring(name) + L"=";
        vars.erase(std::remove_if(vars.begin(), vars.end(), [&](const wstring& v) {
                       return _wcsnicmp(v.c_str(), key.c_str(), key.size()) == 0; }), vars.end());
        if (val) vars.push_back(key + val);
    };
    set(L"DSR_LAUNCHER", L"1");
    set(L"LD_RES_SCALE", RES_ENV[s.res]);
    set(L"DES_RES_SCALE", nullptr);
    set(L"DSR_60FPS", s.fps60 ? L"1" : L"0");
    set(L"DSR_EDGE_WORKERS", nullptr);   // PLAY.bat picks 6 at 60 fps, 2 at 30
    set(L"DES_FULLSCREEN", s.fullscreen ? L"1" : nullptr);
    set(L"DSR_GPU_WARM", s.gpu_warm ? L"1" : L"0");
    set(L"DSR_MOVIES", s.movies ? nullptr : L"0");
    const wstring keys = pad_keys_env();
    set(L"PAD_KEYS", keys.empty() ? nullptr : keys.c_str());
    for (int i = 0; i < 8; i++) set(PICS[i].env, PICS[i].vals[std::clamp(s.pic[i], 0, PICS[i].n - 1)]);
    // Test and diagnostic switches must never reach a player's game from the environment the launcher was started
    // in (a scripted pad file would drive it, a dump would fill the disk). From PR #2 (huanghuangdaquan-beep).
    static const wchar_t* const CLEAR[] = {
        L"PAD_SCRIPT", L"PAD_CMD_FILE", L"PS3_RSX_NULL", L"PS3_NULL_READ_STACK", L"PS3_CRASH_TEST", L"OSK_BOX_AUTO",
        L"LD_FRAME_DUMP", L"LD_SURF_DUMP", L"LD_DRAW_DUMP", L"LD_CAPTURE_AT", L"LD_SHADOW_LOG", L"LD_TEXFLAG_LOG",
        L"DSR_HANGDUMP", L"DSR_HANGDUMP_TRACE", L"DSR_EDGE_CAP", L"DSR_EDGE_REPLAY", L"DSR_DIAG", L"DSR_SECONDS",
        L"SPU_DUMP_UNLIFTED", L"SPU_INTERP_COUNT", L"AUDIO_RATE", L"TS_SLOT_DBG", L"TS_EXIT_HIST", L"PS3_VERBOSE",
        L"DSR_KEY", L"DSR_KEYS"};
    for (const wchar_t* name : CLEAR) set(name, nullptr);
    std::sort(vars.begin(), vars.end(), [](const wstring& a, const wstring& b) {
        return _wcsicmp(a.c_str(), b.c_str()) < 0; });
    wstring out;
    for (const wstring& v : vars) { out += v; out.push_back(L'\0'); }
    out.push_back(L'\0');
    return out;
}

// The keyboard / mouse button icons follow the key bindings: tools\kbm_icons.py --if-stale draws them again when the
// bindings or its art changed (about a second), else returns at once. No Python environment (.venv, made by
// SETUP.bat) or no game files: the icons stay as they are.
static void refresh_icons() {
    const wstring py = at(L".venv\\Scripts\\python.exe"), tool = at(L"tools\\kbm_icons.py");
    if (!exists(py) || !exists(tool) || !exists(at(L"game\\PS3_GAME\\USRDIR\\dvdbnd.bhd5"))) return;
    wstring cmd = L"\"" + py + L"\" \"" + tool + L"\" --if-stale";
    STARTUPINFOW si{};
    si.cb = sizeof si;
    PROCESS_INFORMATION pi{};
    if (!CreateProcessW(py.c_str(), cmd.data(), nullptr, nullptr, FALSE, CREATE_NO_WINDOW, nullptr, g_root.c_str(),
                        &si, &pi))
        return;
    WaitForSingleObject(pi.hProcess, 60000);
    CloseHandle(pi.hThread);
    CloseHandle(pi.hProcess);
}

static HANDLE start_game(const Settings& s) {
    refresh_icons();
    wchar_t cs[MAX_PATH];
    DWORD n = GetEnvironmentVariableW(L"ComSpec", cs, MAX_PATH);
    wstring comspec = (n && n < MAX_PATH) ? wstring(cs, n) : wstring(L"C:\\Windows\\System32\\cmd.exe");
    wstring cmd = L"\"" + comspec + L"\" /d /c \"\"" + at(L"PLAY.bat") + L"\"\"";
    wstring env = game_env(s);
    STARTUPINFOW si{};
    si.cb = sizeof si;
    PROCESS_INFORMATION pi{};
    if (!CreateProcessW(comspec.c_str(), cmd.data(), nullptr, nullptr, FALSE,
                        CREATE_NO_WINDOW | CREATE_UNICODE_ENVIRONMENT, (void*)env.c_str(), g_root.c_str(), &si, &pi))
        return nullptr;
    CloseHandle(pi.hThread);
    return pi.hProcess;
}

static bool game_running() {   // a running exe cannot be opened for writing
    HANDLE f = CreateFileW(exe_path().c_str(), GENERIC_WRITE, 0, nullptr, OPEN_EXISTING, 0, nullptr);
    if (f != INVALID_HANDLE_VALUE) { CloseHandle(f); return false; }
    return GetLastError() == ERROR_SHARING_VIOLATION;
}

static void show_exit(HWND w, DWORD code) {
    if (!code) return;
    if (code == 78) {   // project/win_cpu_guard.c: the build needs AVX2 / FMA / SSE4.1 / AVX-512 (it showed its own box already)
        MessageBoxW(w, L"This build of Dark Souls needs CPU features this computer does not have (AVX2, FMA and "
                       L"SSE4.1, or AVX-512 for a build made on a newer PC).\n\nRun SETUP.bat build again on this "
                       L"computer: it builds for the CPU it runs on.",
                    L"Unhollowed", MB_ICONWARNING);
        return;
    }
    wstring msg = L"Dark Souls stopped with code " + std::to_wstring((long)code) +
                  L".\n\nThe log is logs\\last_run_err.txt";
    if (exists(at(L"logs"))) {
        WIN32_FIND_DATAW fd;
        HANDLE h = FindFirstFileW(at(L"logs\\crash_*.dmp").c_str(), &fd);
        if (h != INVALID_HANDLE_VALUE) { msg += L" (and a crash dump, logs\\crash_*.dmp)"; FindClose(h); }
    }
    msg += L" in the game folder. Open the logs folder now?";
    if (MessageBoxW(w, msg.c_str(), L"Unhollowed", MB_ICONWARNING | MB_YESNO) == IDYES)
        ShellExecuteW(nullptr, L"open", at(L"logs").c_str(), nullptr, nullptr, SW_SHOWNORMAL);
}

// ---------------------------------------------------------------------------------------------
// The window: the Demon's Souls launcher's palette
// ---------------------------------------------------------------------------------------------
namespace nx {
const COLORREF BG = RGB(13, 11, 9), FIELD = RGB(23, 18, 12), GOLD = RGB(201, 165, 90), RULE = RGB(74, 60, 35),
               PANEL_EDGE = RGB(107, 85, 48), BOX = RGB(156, 127, 69), TEXT = RGB(214, 199, 163),
               BRIGHT = RGB(236, 224, 191), MUTED = RGB(133, 116, 84), PRESSED = RGB(32, 25, 15),
               HEADER = RGB(18, 14, 10);
}
enum { ID_RES = 100, ID_FPS, ID_FULL, ID_WARM, ID_PLAY, ID_SAVES, ID_LOGS, ID_WMIN, ID_WCLOSE, ID_MOVIES, ID_CONTROLS,
       ID_PICTURE };
static const UINT WM_GAME_DONE = WM_APP + 1, WM_SETUP_DONE = WM_APP + 2;
static const int W_LOG = 440, HEADER_H = 78;

static HWND g_wnd, g_tip;
static HFONT g_font, g_font_small, g_font_serif, g_font_title, g_font_play;
static HBRUSH g_br_bg, g_br_field;
static std::set<int> g_checkboxes, g_links;
struct Section { const wchar_t* text; int y; };
static std::vector<Section> g_sections;
static int g_dpi = 96, g_layout_h = 420;
static HANDLE g_game;
static wstring g_status;

static int S(int v) { return MulDiv(v, g_dpi, 96); }
static HWND item(int id) { return GetDlgItem(g_wnd, id); }
static bool checked(int id) { return GetWindowLongPtrW(item(id), GWLP_USERDATA) != 0; }
static void check(int id, bool on) { SetWindowLongPtrW(item(id), GWLP_USERDATA, on ? 1 : 0); InvalidateRect(item(id), nullptr, TRUE); }
static void fill(HDC dc, RECT r, COLORREF c) { HBRUSH b = CreateSolidBrush(c); FillRect(dc, &r, b); DeleteObject(b); }
static void frame(HDC dc, RECT r, COLORREF c) { HBRUSH b = CreateSolidBrush(c); FrameRect(dc, &r, b); DeleteObject(b); }

static HWND add(const wchar_t* cls, const wchar_t* text, DWORD style, int id, int x, int y, int w, int h,
                const wchar_t* tip = nullptr) {
    HWND c = CreateWindowExW(0, cls, text, WS_CHILD | WS_VISIBLE | style, S(x), S(y), S(w), S(h), g_wnd,
                             (HMENU)(INT_PTR)id, GetModuleHandleW(nullptr), nullptr);
    SendMessageW(c, WM_SETFONT, (WPARAM)g_font, TRUE);
    if (tip && g_tip) {
        TOOLINFOW ti{};
        ti.cbSize = sizeof ti;
        ti.uFlags = TTF_IDISHWND | TTF_SUBCLASS;
        ti.hwnd = g_wnd;
        ti.uId = (UINT_PTR)c;
        ti.lpszText = (LPWSTR)tip;
        SendMessageW(g_tip, TTM_ADDTOOLW, 0, (LPARAM)&ti);
    }
    return c;
}
static HWND checkbox(const wchar_t* text, int id, int x, int y, int w, bool on, const wchar_t* tip) {
    HWND c = add(L"BUTTON", text, BS_OWNERDRAW | WS_TABSTOP, id, x, y, w, 24, tip);
    g_checkboxes.insert(id);
    SetWindowLongPtrW(c, GWLP_USERDATA, on ? 1 : 0);
    return c;
}
static HWND combo(int id, int x, int y, int w, const wchar_t* const* items, int n, int sel, const wchar_t* tip) {
    HWND c = add(L"COMBOBOX", L"", CBS_DROPDOWNLIST | WS_TABSTOP | WS_VSCROLL, id, x, y, w, 240, tip);
    SetWindowTheme(c, L"DarkMode_CFD", nullptr);
    for (int i = 0; i < n; i++) SendMessageW(c, CB_ADDSTRING, 0, (LPARAM)items[i]);
    SendMessageW(c, CB_SETCURSEL, sel, 0);
    return c;
}
static void label(const wchar_t* text, int x, int y, int w) {
    HWND c = add(L"STATIC", text, SS_LEFT | SS_CENTERIMAGE, -1, x, y, w, 26);
    (void)c;
}

static void set_status(const wstring& s) {
    g_status = s;
    RECT r{0, S(g_layout_h - 34), S(W_LOG), S(g_layout_h - 12)};
    InvalidateRect(g_wnd, &r, TRUE);
}

static void read_controls() {
    g_set.res = std::clamp((int)SendMessageW(item(ID_RES), CB_GETCURSEL, 0, 0), 0, RES_N - 1);
    g_set.fps60 = SendMessageW(item(ID_FPS), CB_GETCURSEL, 0, 0) == 1 ? 0 : 1;
    g_set.fullscreen = checked(ID_FULL);
    g_set.gpu_warm = checked(ID_WARM);
    g_set.movies = checked(ID_MOVIES);
}

static bool ready_to_play() { return exists(exe_path()) && exists(eboot_path()); }

static void update_status() {
    if (HWND play = item(ID_PLAY)) {   // not built yet: the big button sets the game up instead
        SetWindowTextW(play, ready_to_play() ? L"PLAY" : L"SET UP");
        InvalidateRect(play, nullptr, TRUE);
    }
    if (g_game) { set_status(L"Dark Souls is running. This window comes back when it closes."); return; }
    if (!ready_to_play()) {
        set_status(L"Not set up yet: SET UP builds the game from your disc image (SETUP.bat).");
        return;
    }
    set_status(L"Ready. Saves are kept in the saves folder.");
}

static void create_controls() {
    using namespace nx;
    g_sections.clear();
    const int x = 28, w = W_LOG - 56;
    add(L"BUTTON", L"", BS_OWNERDRAW, ID_WMIN, W_LOG - 76, 0, 38, 30);
    add(L"BUTTON", L"", BS_OWNERDRAW, ID_WCLOSE, W_LOG - 38, 0, 38, 30);

    int y = HEADER_H + 18;
    g_sections.push_back({L"Display", y});
    y += 30;
    label(L"Resolution", x, y, 110);
    combo(ID_RES, x + 112, y, w - 112, RES_LABEL, RES_N, g_set.res,
          L"Internal resolution: the game draws at this size and the window shows it scaled to fit. "
          L"1x is the PS3's 1280 x 720; higher is sharper and needs more GPU.");
    y += 36;
    label(L"Frame rate", x, y, 110);
    combo(ID_FPS, x + 112, y, w - 112, FPS_LABEL, 2, g_set.fps60 ? 0 : 1,
          L"60 fps: the frame-rate unlock with the game speed kept right. 30 fps: the PS3 game as it shipped "
          L"(lighter on the CPU).");
    y += 38;
    checkbox(L"Fullscreen (Alt+Enter or F11 switches in game)", ID_FULL, x, y, w, g_set.fullscreen != 0,
             L"Start in borderless fullscreen. Alt+Enter or F11 toggles it while playing.");
    y += 30;
    checkbox(L"Play the movies", ID_MOVIES, x, y, w, g_set.movies != 0,
             L"The opening and story movies. Off: the game skips them.");
    y += 32;
    add(L"BUTTON", L"Controls...", BS_OWNERDRAW | WS_TABSTOP, ID_CONTROLS, x, y, 120, 22,
        L"Keyboard and mouse keys: change any of them. The button prompts in the game follow them.");
    add(L"BUTTON", L"Picture...", BS_OWNERDRAW | WS_TABSTOP, ID_PICTURE, x + 132, y, 120, 22,
        L"Picture filters: anti-aliasing (FXAA / SMAA), sharpening, vibrance, contrast, colour grade, "
        L"vignette, film grain, texture filtering.");
    g_links.insert(ID_CONTROLS);
    g_links.insert(ID_PICTURE);
    y += 36;
    g_sections.push_back({L"System", y});
    y += 30;
    checkbox(L"Keep the GPU warm", ID_WARM, x, y, w, g_set.gpu_warm != 0,
             L"Keeps the graphics card from idling between frames. Needed on PCs whose power supply shuts off "
             L"on sudden GPU load changes; elsewhere it only costs some power. On by default.");
    y += 44;
    add(L"BUTTON", L"PLAY", BS_OWNERDRAW | WS_TABSTOP, ID_PLAY, x, y, w, 52);
    y += 64;
    add(L"BUTTON", L"Saves folder", BS_OWNERDRAW | WS_TABSTOP, ID_SAVES, x, y, 120, 22);
    add(L"BUTTON", L"Logs folder", BS_OWNERDRAW | WS_TABSTOP, ID_LOGS, x + w - 120, y, 120, 22);
    g_links.insert(ID_SAVES);
    g_links.insert(ID_LOGS);
    y += 30;
    g_layout_h = y + 40;
}

static void draw_button(const DRAWITEMSTRUCT* d) {
    using namespace nx;
    HDC dc = d->hDC;
    RECT r = d->rcItem;
    const int id = (int)d->CtlID;
    const bool off = d->itemState & ODS_DISABLED, down = d->itemState & ODS_SELECTED,
               focus = (d->itemState & ODS_FOCUS) && !(d->itemState & ODS_NOFOCUSRECT);
    wchar_t t[256];
    GetWindowTextW(d->hwndItem, t, 256);
    SetBkMode(dc, TRANSPARENT);
    if (id == ID_WMIN || id == ID_WCLOSE) {
        fill(dc, r, down ? PRESSED : HEADER);
        HPEN pen = CreatePen(PS_SOLID, std::max(1, S(1)), GOLD);
        HGDIOBJ op = SelectObject(dc, pen);
        const int cx = (r.left + r.right) / 2, cy = (r.top + r.bottom) / 2, k = S(5);
        if (id == ID_WMIN) {
            MoveToEx(dc, cx - k, cy + S(3), nullptr);
            LineTo(dc, cx + k + 1, cy + S(3));
        } else {
            MoveToEx(dc, cx - k, cy - k, nullptr);
            LineTo(dc, cx + k + 1, cy + k + 1);
            MoveToEx(dc, cx + k, cy - k, nullptr);
            LineTo(dc, cx - k - 1, cy + k + 1);
        }
        SelectObject(dc, op);
        DeleteObject(pen);
        return;
    }
    if (g_links.count(id)) {
        fill(dc, r, BG);
        HGDIOBJ old = SelectObject(dc, g_font_small);
        SetTextColor(dc, off ? MUTED : down ? BRIGHT : BOX);
        DrawTextW(dc, t, -1, &r, DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX);
        if (focus) fill(dc, RECT{r.left + S(10), r.bottom - S(2), r.right - S(10), r.bottom - S(1)}, GOLD);
        SelectObject(dc, old);
        return;
    }
    if (g_checkboxes.count(id)) {
        fill(dc, r, BG);
        const int b = S(13), top = (r.top + r.bottom - b) / 2;
        RECT box{r.left + S(1), top, r.left + S(1) + b, top + b};
        frame(dc, box, off ? RULE : BOX);
        if (GetWindowLongPtrW(d->hwndItem, GWLP_USERDATA)) {
            RECT in = box;
            InflateRect(&in, -S(3), -S(3));
            fill(dc, in, off ? MUTED : GOLD);
        }
        RECT tr = r;
        tr.left = box.right + S(9);
        HGDIOBJ old = SelectObject(dc, g_font);
        SetTextColor(dc, off ? MUTED : TEXT);
        DrawTextW(dc, t, -1, &tr, DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS | DT_NOPREFIX);
        if (focus) {
            RECT m = tr;
            DrawTextW(dc, t, -1, &m, DT_CALCRECT | DT_SINGLELINE | DT_NOPREFIX);
            const int y = (tr.top + tr.bottom + (m.bottom - m.top)) / 2;
            fill(dc, RECT{tr.left, y, std::min<LONG>(m.right, tr.right), y + S(1)}, GOLD);
        }
        SelectObject(dc, old);
        return;
    }
    // PLAY: a double gold frame with the serif label
    fill(dc, r, down ? PRESSED : BG);
    frame(dc, r, RULE);
    RECT in = r;
    InflateRect(&in, -S(4), -S(4));
    frame(dc, in, off ? RULE : GOLD);
    if (focus) {
        InflateRect(&in, -S(2), -S(2));
        frame(dc, in, BOX);
    }
    HGDIOBJ old = SelectObject(dc, g_font_play);
    SetTextColor(dc, off ? MUTED : BRIGHT);
    SetTextCharacterExtra(dc, S(4));
    DrawTextW(dc, t, -1, &r, DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX);
    SetTextCharacterExtra(dc, 0);
    SelectObject(dc, old);
}

static void paint_window(HDC dc, const RECT& rc) {
    using namespace nx;
    SetBkMode(dc, TRANSPARENT);
    fill(dc, rc, BG);
    fill(dc, RECT{0, 0, rc.right, S(HEADER_H)}, HEADER);
    HGDIOBJ old = SelectObject(dc, g_font_title);
    SetTextColor(dc, BRIGHT);
    SetTextCharacterExtra(dc, S(3));
    RECT t{S(26), S(14), rc.right - S(80), S(52)};
    DrawTextW(dc, L"Unhollowed", -1, &t, DT_LEFT | DT_TOP | DT_SINGLELINE | DT_NOPREFIX);
    SetTextCharacterExtra(dc, 0);
    SelectObject(dc, g_font_serif);
    SetTextColor(dc, GOLD);
    RECT st{S(28), S(50), rc.right - S(20), S(72)};
    DrawTextW(dc, L"Dark Souls native port", -1, &st, DT_LEFT | DT_TOP | DT_SINGLELINE | DT_NOPREFIX);
    fill(dc, RECT{0, S(HEADER_H), rc.right, S(HEADER_H) + 1}, RULE);
    for (const Section& sec : g_sections) {
        SelectObject(dc, g_font_serif);
        SetTextColor(dc, GOLD);
        RECT m{0, 0, 0, 0};
        DrawTextW(dc, sec.text, -1, &m, DT_CALCRECT | DT_SINGLELINE | DT_NOPREFIX);
        RECT tr{S(28), S(sec.y), S(28) + (m.right - m.left), S(sec.y) + (m.bottom - m.top)};
        DrawTextW(dc, sec.text, -1, &tr, DT_LEFT | DT_TOP | DT_SINGLELINE | DT_NOPREFIX);
        const int ly = (tr.top + tr.bottom) / 2 + 1;
        fill(dc, RECT{tr.right + S(10), ly, rc.right - S(28), ly + 1}, RULE);
    }
    SelectObject(dc, g_font_small);
    SetTextColor(dc, MUTED);
    RECT sr{S(28), S(g_layout_h - 34), rc.right - S(28), S(g_layout_h - 12)};
    DrawTextW(dc, g_status.c_str(), -1, &sr, DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS | DT_NOPREFIX);
    frame(dc, rc, PANEL_EDGE);
    SelectObject(dc, old);
}

static DWORD WINAPI wait_game(void* h) {
    WaitForSingleObject((HANDLE)h, INFINITE);
    PostMessageW(g_wnd, WM_GAME_DONE, 0, 0);
    return 0;
}

static DWORD WINAPI wait_setup(void* h) {
    WaitForSingleObject((HANDLE)h, INFINITE);
    CloseHandle((HANDLE)h);
    PostMessageW(g_wnd, WM_SETUP_DONE, 0, 0);
    return 0;
}

// ---------------------------------------------------------------------------------------------
// The Controls and Picture windows (ported from the Demon's Souls launcher, its NOTES fixes 103 / 217)
// ---------------------------------------------------------------------------------------------
struct KeyDef { const wchar_t* name; int vk; const wchar_t* label; };
static const KeyDef KEYDEFS[] = {
    {L"LMB", VK_LBUTTON, L"Left mouse"}, {L"RMB", VK_RBUTTON, L"Right mouse"}, {L"MMB", VK_MBUTTON, L"Middle mouse"},
    {L"MB4", VK_XBUTTON1, L"Mouse 4"}, {L"MB5", VK_XBUTTON2, L"Mouse 5"}, {L"SPACE", VK_SPACE, L"Space"},
    {L"SHIFT", VK_LSHIFT, L"Shift"}, {L"RSHIFT", VK_RSHIFT, L"Right Shift"}, {L"CTRL", VK_LCONTROL, L"Ctrl"},
    {L"RCTRL", VK_RCONTROL, L"Right Ctrl"}, {L"ALT", VK_LMENU, L"Alt"}, {L"RALT", VK_RMENU, L"Right Alt"},
    {L"TAB", VK_TAB, L"Tab"}, {L"ENTER", VK_RETURN, L"Enter"}, {L"BACK", VK_BACK, L"Backspace"},
    {L"CAPS", VK_CAPITAL, L"Caps Lock"}, {L"UP", VK_UP, L"Up"}, {L"DOWN", VK_DOWN, L"Down"}, {L"LEFT", VK_LEFT, L"Left"},
    {L"RIGHT", VK_RIGHT, L"Right"}, {L"INS", VK_INSERT, L"Insert"}, {L"DEL", VK_DELETE, L"Delete"},
    {L"HOME", VK_HOME, L"Home"}, {L"END", VK_END, L"End"}, {L"PGUP", VK_PRIOR, L"Page Up"},
    {L"PGDN", VK_NEXT, L"Page Down"}, {L"F2", VK_F2, L"F2"}, {L"F3", VK_F3, L"F3"}, {L"F4", VK_F4, L"F4"},
    {L"F5", VK_F5, L"F5"}, {L"F6", VK_F6, L"F6"}, {L"F7", VK_F7, L"F7"}, {L"F8", VK_F8, L"F8"}, {L"F9", VK_F9, L"F9"},
    {L"F10", VK_F10, L"F10"},
    {L"NUM0", VK_NUMPAD0, L"Num 0"}, {L"NUM1", VK_NUMPAD1, L"Num 1"}, {L"NUM2", VK_NUMPAD2, L"Num 2"},
    {L"NUM3", VK_NUMPAD3, L"Num 3"}, {L"NUM4", VK_NUMPAD4, L"Num 4"}, {L"NUM5", VK_NUMPAD5, L"Num 5"},
    {L"NUM6", VK_NUMPAD6, L"Num 6"}, {L"NUM7", VK_NUMPAD7, L"Num 7"}, {L"NUM8", VK_NUMPAD8, L"Num 8"},
    {L"NUM9", VK_NUMPAD9, L"Num 9"}, {L"MINUS", VK_OEM_MINUS, nullptr}, {L"EQUALS", VK_OEM_PLUS, nullptr},
    {L"LBRACKET", VK_OEM_4, nullptr}, {L"RBRACKET", VK_OEM_6, nullptr}, {L"BACKSLASH", VK_OEM_5, nullptr},
    {L"SEMICOLON", VK_OEM_1, nullptr}, {L"QUOTE", VK_OEM_7, nullptr}, {L"COMMA", VK_OEM_COMMA, nullptr},
    {L"PERIOD", VK_OEM_PERIOD, nullptr}, {L"SLASH", VK_OEM_2, nullptr}, {L"GRAVE", VK_OEM_3, nullptr},
};
// A..Z: the US QWERTY scan code of each letter. Letters are stored by position, as the game reads them (AZERTY
// players get the same hand positions): the key pressed here is turned into the US letter in that place, and shown
// as this keyboard's letter there.
static const unsigned char US_SC[26] = {0x1E, 0x30, 0x2E, 0x20, 0x12, 0x21, 0x22, 0x23, 0x17, 0x24, 0x25, 0x26, 0x32,
                                         0x31, 0x18, 0x19, 0x10, 0x13, 0x1F, 0x14, 0x16, 0x2F, 0x11, 0x2D, 0x15, 0x2C};
static HKL key_layout() { return GetKeyboardLayout(0); }
static wstring key_name_of_vk(int vk) {   // "" = not a key the game takes
    if (vk >= '0' && vk <= '9') return wstring(1, (wchar_t)vk);
    if (vk >= 'A' && vk <= 'Z') {
        UINT sc = MapVirtualKeyExW((UINT)vk, MAPVK_VK_TO_VSC, key_layout());
        for (int i = 0; i < 26; ++i)
            if (US_SC[i] == sc) return wstring(1, (wchar_t)(L'A' + i));
        return wstring(1, (wchar_t)vk);
    }
    for (auto& k : KEYDEFS)
        if (k.vk == vk) return k.name;
    return L"";
}
static wstring key_label(const wstring& name) {   // what a slot shows
    if (name.empty()) return L"-";
    if (name.size() == 1 && name[0] >= L'A' && name[0] <= L'Z') {
        UINT vk = MapVirtualKeyExW(US_SC[name[0] - L'A'], MAPVK_VSC_TO_VK, key_layout());
        if (vk >= 'A' && vk <= 'Z') return wstring(1, (wchar_t)vk);
    }
    if (name.size() == 1) return name;
    for (auto& k : KEYDEFS)
        if (name == k.name) {
            if (k.label) return k.label;
            wchar_t c = (wchar_t)(MapVirtualKeyExW((UINT)k.vk, MAPVK_VK_TO_CHAR, key_layout()) & 0x7FFF);
            return c > L' ' ? wstring(1, c) : wstring(k.name);
        }
    return name;
}

// Both windows share one class: dark like the launcher, standard controls on it.
enum { ID_K_FIRST = 300, ID_K_RESET = 400, ID_K_DONE, ID_K_STATUS, ID_K_HELP, ID_P_FIRST = 420, ID_P_RESET = 440,
       ID_P_DONE, ID_P_HELP };
static HWND g_kw, g_pw;           // the Controls window, the Picture window
static int g_listen = -1;         // slot (action * 2 + 0/1) waiting for a key
static bool g_listen_armed;       // everything was released since the click that started it
static bool g_keys_changed;
static ULONGLONG g_key_set_at;    // a key was just set: the click / right-click that set it is not a command too

static void keys_refresh() {
    for (int a = 0; a < N_ACTIONS; ++a)
        for (int k = 0; k < 2; ++k) {
            int slot = a * 2 + k;
            SetWindowTextW(GetDlgItem(g_kw, ID_K_FIRST + slot), slot == g_listen ? L"press a key..." : key_label(g_keys[a][k]).c_str());
        }
}
static void keys_status(const wstring& t) { SetWindowTextW(GetDlgItem(g_kw, ID_K_STATUS), t.c_str()); }

static bool key_down(int vk) { return (GetAsyncKeyState(vk) & 0x8000) != 0; }
static void keys_poll() {   // the timer while a slot listens: the first key or mouse button pressed
    if (g_listen < 0 || GetForegroundWindow() != g_kw) return;
    std::vector<int> vks = {VK_ESCAPE, VK_F1, VK_F11, VK_F12, VK_LWIN, VK_RWIN};
    for (int c = '0'; c <= '9'; ++c) vks.push_back(c);
    for (int c = 'A'; c <= 'Z'; ++c) vks.push_back(c);
    for (auto& k : KEYDEFS) vks.push_back(k.vk);
    int hit = 0;
    for (int vk : vks)
        if (key_down(vk)) { hit = vk; break; }
    if (!g_listen_armed) { if (!hit) g_listen_armed = true; return; }   // the click (or a key) that started it
    if (!hit) return;
    const int slot = g_listen, a = slot / 2, k = slot % 2;
    g_listen = -1;
    KillTimer(g_kw, 1);
    g_key_set_at = GetTickCount64();
    if (hit == VK_ESCAPE) { keys_status(L"Cancelled."); keys_refresh(); return; }
    if (hit == VK_F1 || hit == VK_F11 || hit == VK_F12 || hit == VK_LWIN || hit == VK_RWIN) {
        keys_status(L"That key is taken (F1 frees the mouse, F11 fullscreen, F12 a capture). Pick another one.");
        keys_refresh();
        return;
    }
    wstring name = key_name_of_vk(hit);
    if (name.empty()) { keys_refresh(); return; }
    wstring moved;
    for (int b = 0; b < N_ACTIONS; ++b)
        for (int j = 0; j < 2; ++j)
            if ((b != a || j != k) && g_keys[b][j] == name) {
                g_keys[b][j].clear();
                if (j == 0) { g_keys[b][0] = g_keys[b][1]; g_keys[b][1].clear(); }
                moved = ACTIONS[b].label;
            }
    g_keys[a][k] = name;
    if (k == 1 && g_keys[a][0].empty()) { g_keys[a][0] = name; g_keys[a][1].clear(); }
    g_keys_changed = true;
    keys_status(moved.empty() ? key_label(name) + L" is now " + ACTIONS[a].label + L"."
                              : key_label(name) + L" is now " + ACTIONS[a].label + L" (taken off " + moved + L").");
    keys_refresh();
}

static void pic_refresh() {
    for (int i = 0; i < 8; i++)
        SendMessageW(GetDlgItem(g_pw, ID_P_FIRST + i), CB_SETCURSEL, std::clamp(g_set.pic[i], 0, PICS[i].n - 1), 0);
}

static LRESULT CALLBACK popup_proc(HWND w, UINT m, WPARAM wp, LPARAM lp) {
    using namespace nx;
    switch (m) {
    case WM_COMMAND: {
        const int id = LOWORD(wp);
        if (w == g_pw) {
            if (id >= ID_P_FIRST && id < ID_P_FIRST + 8 && HIWORD(wp) == CBN_SELCHANGE) {
                const int k = (int)SendMessageW((HWND)lp, CB_GETCURSEL, 0, 0);
                if (k >= 0 && k < PICS[id - ID_P_FIRST].n) g_set.pic[id - ID_P_FIRST] = k;
            } else if (id == ID_P_RESET) {
                for (int i = 0; i < 8; i++) g_set.pic[i] = PICS[i].def;
                pic_refresh();
            } else if (id == ID_P_DONE) DestroyWindow(w);
            return 0;
        }
        if (GetTickCount64() - g_key_set_at < 500) return 0;   // the mouse button / Space that was just bound
        if (id >= ID_K_FIRST && id < ID_K_FIRST + 2 * N_ACTIONS) {
            g_listen = id - ID_K_FIRST;
            SetFocus(w);   // keys go to the window, not to a button (Space would click it again)
            g_listen_armed = false;
            keys_status(L"Press the key or mouse button for " + wstring(ACTIONS[g_listen / 2].label) + L" (Esc cancels).");
            keys_refresh();
            SetTimer(w, 1, 15, nullptr);
        } else if (id == ID_K_RESET) {
            for (int a = 0; a < N_ACTIONS; ++a) split_keys(ACTIONS[a].def, g_keys[a]);
            g_listen = -1;
            g_keys_changed = true;
            keys_status(L"Back to the default keys.");
            keys_refresh();
        } else if (id == ID_K_DONE) DestroyWindow(w);
        return 0;
    }
    case WM_CONTEXTMENU: {   // right-click a slot: clear it
        if (w != g_kw) break;
        int id = GetDlgCtrlID((HWND)wp);
        if (GetTickCount64() - g_key_set_at < 500) return 0;   // the right button was just bound
        if (g_listen < 0 && id >= ID_K_FIRST && id < ID_K_FIRST + 2 * N_ACTIONS) {
            int a = (id - ID_K_FIRST) / 2, k = (id - ID_K_FIRST) % 2;
            g_keys[a][k].clear();
            if (k == 0) { g_keys[a][0] = g_keys[a][1]; g_keys[a][1].clear(); }
            g_keys_changed = true;
            keys_status(wstring(ACTIONS[a].label) + (g_keys[a][0].empty() ? L" has no key now." : L": one key less."));
            keys_refresh();
        }
        return 0;
    }
    case WM_TIMER: keys_poll(); return 0;
    case WM_CTLCOLORSTATIC: {
        HDC dc = (HDC)wp;
        const int id = GetDlgCtrlID((HWND)lp);
        SetTextColor(dc, id == ID_K_HELP || id == ID_K_STATUS || id == ID_P_HELP ? MUTED : TEXT);
        SetBkColor(dc, BG);
        return (LRESULT)g_br_bg;
    }
    case WM_CTLCOLORLISTBOX:
    case WM_CTLCOLOREDIT: {
        HDC dc = (HDC)wp;
        SetTextColor(dc, BRIGHT);
        SetBkColor(dc, FIELD);
        return (LRESULT)g_br_field;
    }
    case WM_CLOSE: DestroyWindow(w); return 0;
    case WM_DESTROY:
        if (w == g_kw) {
            KillTimer(w, 1);
            g_listen = -1;
            if (g_keys_changed) save_keys();
            g_kw = nullptr;
        } else {
            save_settings();
            g_pw = nullptr;
        }
        EnableWindow(g_wnd, TRUE);
        SetForegroundWindow(g_wnd);
        return 0;
    }
    return DefWindowProcW(w, m, wp, lp);
}

static HWND popup_window(const wchar_t* title, int cw, int ch) {
    static bool reg = false;
    if (!reg) {
        WNDCLASSEXW wc{sizeof wc};
        wc.lpfnWndProc = popup_proc;
        wc.hInstance = GetModuleHandleW(nullptr);
        wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
        wc.hbrBackground = g_br_bg;
        wc.lpszClassName = L"UnhollowedPopup";
        RegisterClassExW(&wc);
        reg = true;
    }
    const DWORD style = WS_OVERLAPPED | WS_CAPTION | WS_SYSMENU;
    RECT r{0, 0, S(cw), S(ch)};
    AdjustWindowRect(&r, style, FALSE);
    RECT pr;
    GetWindowRect(g_wnd, &pr);
    return CreateWindowExW(0, L"UnhollowedPopup", title, style, pr.left + 20, pr.top + 20, r.right - r.left,
                           r.bottom - r.top, g_wnd, nullptr, GetModuleHandleW(nullptr), nullptr);
}
static HWND popup_add(HWND parent, const wchar_t* cls, const wchar_t* text, DWORD st, int id, int x, int y, int w, int h,
                      const wchar_t* tip = nullptr) {
    HWND c = CreateWindowExW(0, cls, text, WS_CHILD | WS_VISIBLE | st, S(x), S(y), S(w), S(h), parent,
                             (HMENU)(INT_PTR)id, GetModuleHandleW(nullptr), nullptr);
    SendMessageW(c, WM_SETFONT, (WPARAM)g_font, FALSE);
    SetWindowTheme(c, !_wcsicmp(cls, WC_COMBOBOXW) ? L"DarkMode_CFD" : L"DarkMode_Explorer", nullptr);
    if (tip && g_tip) {
        TOOLINFOW ti{};
        ti.cbSize = sizeof ti;
        ti.uFlags = TTF_IDISHWND | TTF_SUBCLASS;
        ti.hwnd = parent;
        ti.uId = (UINT_PTR)c;
        ti.lpszText = (LPWSTR)tip;
        SendMessageW(g_tip, TTM_ADDTOOLW, 0, (LPARAM)&ti);
    }
    return c;
}

static void on_controls() {
    if (g_kw) { SetForegroundWindow(g_kw); return; }
    const int ROWS = (N_ACTIONS + 1) / 2, CW = 340, TOP = 100, RH = 27;
    const int cw = 2 * CW + 16, ch = TOP + ROWS * RH + 90;
    g_kw = popup_window(L"Controls - keyboard and mouse", cw, ch);
    if (!g_kw) return;
    g_keys_changed = false;
    popup_add(g_kw, L"STATIC",
              L"Click a slot, then press the key or mouse button for it. Right-click a slot to clear it. Two keys per "
              L"action; a key goes to one action only. Fixed keys: F1 frees the mouse, F11 / Alt+Enter fullscreen, "
              L"F12 a capture. In menus pointing at an item selects it, the left / right mouse buttons confirm / go back "
              L"and the wheel scrolls. The "
              L"button prompts in the game follow these keys while you play with the keyboard. "
              L"An Xbox controller always works too (DualShock / DualSense: Steam Input or DS4Windows).",
              SS_LEFT, ID_K_HELP, 12, 8, cw - 24, TOP - 14);
    for (int a = 0; a < N_ACTIONS; ++a) {
        int col = a / ROWS, row = a % ROWS;
        int x = 12 + col * (CW + 8), y = TOP + row * RH;
        popup_add(g_kw, L"STATIC", ACTIONS[a].label, SS_LEFT, -1, x, y + 4, 144, 20);
        for (int k = 0; k < 2; ++k)
            popup_add(g_kw, WC_BUTTONW, L"", BS_PUSHBUTTON, ID_K_FIRST + a * 2 + k, x + 148 + k * 94, y, 90, 24);
    }
    int y = TOP + ROWS * RH + 8;
    popup_add(g_kw, L"STATIC", L"", SS_LEFT, ID_K_STATUS, 12, y, cw - 24, 36);
    y += 42;
    popup_add(g_kw, WC_BUTTONW, L"Reset to defaults", BS_PUSHBUTTON, ID_K_RESET, 12, y, 140, 28);
    popup_add(g_kw, WC_BUTTONW, L"Done", BS_DEFPUSHBUTTON, ID_K_DONE, cw - 12 - 100, y, 100, 28);
    keys_refresh();
    keys_status(L"Saved when this window closes.");
    EnableWindow(g_wnd, FALSE);
    ShowWindow(g_kw, SW_SHOW);
}

static void on_picture() {
    if (g_pw) { SetForegroundWindow(g_pw); return; }
    const int TOP = 64, RH = 32, cw = 420, ch = TOP + 8 * RH + 56;
    g_pw = popup_window(L"Picture filters", cw, ch);
    if (!g_pw) return;
    popup_add(g_pw, L"STATIC",
              L"Applied to the finished frame, before it is scaled to the window; the HUD and menus included. "
              L"Hover an option for what it does. Saved when this window closes.",
              SS_LEFT, ID_P_HELP, 12, 8, cw - 24, TOP - 14);
    for (int i = 0; i < 8; i++) {
        const PicOpt& p = PICS[i];
        const int y = TOP + i * RH;
        popup_add(g_pw, L"STATIC", p.label, SS_LEFT, -1, 12, y + 3, 140, 20);
        HWND cb = popup_add(g_pw, WC_COMBOBOXW, nullptr, CBS_DROPDOWNLIST | WS_TABSTOP | WS_VSCROLL, ID_P_FIRST + i,
                            156, y, cw - 156 - 12, 200, p.tip);
        for (int k = 0; k < p.n; k++) SendMessageW(cb, CB_ADDSTRING, 0, (LPARAM)p.names[k]);
    }
    const int y = TOP + 8 * RH + 14;
    popup_add(g_pw, WC_BUTTONW, L"All off", BS_PUSHBUTTON, ID_P_RESET, 12, y, 120, 28);
    popup_add(g_pw, WC_BUTTONW, L"Done", BS_DEFPUSHBUTTON, ID_P_DONE, cw - 12 - 100, y, 100, 28);
    pic_refresh();
    EnableWindow(g_wnd, FALSE);
    ShowWindow(g_pw, SW_SHOW);
}

// SET UP: SETUP.bat in a console window of its own (it asks for the disc image and shows its progress there).
static void on_setup() {
    if (!exists(at(L"SETUP.bat"))) { set_status(L"SETUP.bat is missing from this folder."); return; }
    wchar_t cs[MAX_PATH];
    DWORD n = GetEnvironmentVariableW(L"ComSpec", cs, MAX_PATH);
    wstring comspec = (n && n < MAX_PATH) ? wstring(cs, n) : wstring(L"C:\\Windows\\System32\\cmd.exe");
    wstring cmd = L"\"" + comspec + L"\" /d /c \"\"" + at(L"SETUP.bat") + L"\"\"";
    SetEnvironmentVariableW(L"DSR_FROM_LAUNCHER", L"1");   // SETUP.bat: do not open another launcher at the end
    STARTUPINFOW si{};
    si.cb = sizeof si;
    PROCESS_INFORMATION pi{};
    if (!CreateProcessW(comspec.c_str(), cmd.data(), nullptr, nullptr, FALSE, CREATE_NEW_CONSOLE, nullptr,
                        g_root.c_str(), &si, &pi)) {
        set_status(L"Could not start SETUP.bat.");
        return;
    }
    CloseHandle(pi.hThread);
    EnableWindow(item(ID_PLAY), FALSE);
    set_status(L"Setting up in the other window. This one updates when it is done.");
    CloseHandle(CreateThread(nullptr, 0, wait_setup, pi.hProcess, 0, nullptr));
}

static void on_play() {
    read_controls();
    save_settings();
    if (!ready_to_play()) { on_setup(); return; }
    if (game_running()) {
        MessageBoxW(g_wnd, L"Dark Souls is already running (maybe stuck on a black screen). Close it first.",
                    L"Unhollowed", MB_ICONINFORMATION);
        return;
    }
    g_game = start_game(g_set);
    if (!g_game) { set_status(L"Could not start PLAY.bat."); return; }
    update_status();
    EnableWindow(item(ID_PLAY), FALSE);
    ShowWindow(g_wnd, SW_HIDE);
    CloseHandle(CreateThread(nullptr, 0, wait_game, g_game, 0, nullptr));
}

static void open_folder(const wchar_t* rel) {
    wstring p = at(rel);
    CreateDirectoryW(p.c_str(), nullptr);
    ShellExecuteW(nullptr, L"open", p.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
}

static LRESULT CALLBACK wnd_proc(HWND w, UINT m, WPARAM wp, LPARAM lp) {
    using namespace nx;
    switch (m) {
    case WM_NCHITTEST: {   // drag by the header
        POINT p{GET_X_LPARAM(lp), GET_Y_LPARAM(lp)};
        ScreenToClient(w, &p);
        if (p.y >= 0 && p.y < S(HEADER_H)) return HTCAPTION;
        return HTCLIENT;
    }
    case WM_COMMAND: {
        const int id = LOWORD(wp);
        if (id == ID_PLAY) on_play();
        else if (id == ID_WCLOSE) SendMessageW(w, WM_CLOSE, 0, 0);
        else if (id == ID_WMIN) ShowWindow(w, SW_MINIMIZE);
        else if (id == ID_SAVES) open_folder(L"saves");
        else if (id == ID_LOGS) open_folder(L"logs");
        else if (id == ID_CONTROLS) on_controls();
        else if (id == ID_PICTURE) { read_controls(); on_picture(); }
        else if (g_checkboxes.count(id) && HIWORD(wp) == BN_CLICKED) check(id, !checked(id));
        return 0;
    }
    case WM_SETUP_DONE:
        EnableWindow(item(ID_PLAY), TRUE);
        update_status();
        SetForegroundWindow(w);
        return 0;
    case WM_GAME_DONE: {
        DWORD code = 0;
        if (g_game) { GetExitCodeProcess(g_game, &code); CloseHandle(g_game); g_game = nullptr; }
        EnableWindow(item(ID_PLAY), TRUE);
        ShowWindow(w, SW_SHOW);
        SetForegroundWindow(w);
        update_status();
        show_exit(w, code);
        return 0;
    }
    case WM_CTLCOLORSTATIC: {
        HDC dc = (HDC)wp;
        SetTextColor(dc, TEXT);
        SetBkColor(dc, BG);
        return (LRESULT)g_br_bg;
    }
    case WM_CTLCOLORLISTBOX:
    case WM_CTLCOLOREDIT: {
        HDC dc = (HDC)wp;
        SetTextColor(dc, BRIGHT);
        SetBkColor(dc, FIELD);
        return (LRESULT)g_br_field;
    }
    case WM_DRAWITEM:
        draw_button((const DRAWITEMSTRUCT*)lp);
        return TRUE;
    case WM_ERASEBKGND:
        return 1;
    case WM_PAINT: {
        PAINTSTRUCT ps;
        HDC dc = BeginPaint(w, &ps);
        RECT rc;
        GetClientRect(w, &rc);
        HDC mem = CreateCompatibleDC(dc);   // double-buffered: no flicker under the controls
        HBITMAP bm = CreateCompatibleBitmap(dc, rc.right, rc.bottom);
        HGDIOBJ ob = SelectObject(mem, bm);
        paint_window(mem, rc);
        BitBlt(dc, 0, 0, rc.right, rc.bottom, mem, 0, 0, SRCCOPY);
        SelectObject(mem, ob);
        DeleteObject(bm);
        DeleteDC(mem);
        EndPaint(w, &ps);
        return 0;
    }
    case WM_CLOSE:
        read_controls();
        save_settings();
        DestroyWindow(w);
        return 0;
    case WM_DESTROY:
        PostQuitMessage(0);
        return 0;
    }
    return DefWindowProcW(w, m, wp, lp);
}

static HFONT make_font(int pct, const wchar_t* face, bool bold = false) {
    NONCLIENTMETRICSW nm{};
    nm.cbSize = sizeof nm;
    SystemParametersInfoW(SPI_GETNONCLIENTMETRICS, sizeof nm, &nm, 0);
    LOGFONTW lf = nm.lfMessageFont;
    lf.lfHeight = MulDiv(MulDiv(lf.lfHeight, pct, 100), g_dpi, 96);
    lf.lfWeight = bold ? FW_BOLD : FW_NORMAL;
    lf.lfQuality = CLEARTYPE_QUALITY;
    if (face) wcscpy_s(lf.lfFaceName, face);
    return CreateFontIndirectW(&lf);
}

int WINAPI wWinMain(HINSTANCE inst, HINSTANCE, LPWSTR, int show) {
    if (!find_root()) {
        MessageBoxW(nullptr, L"Put UnhollowedLauncher.exe in the Unhollowed folder, next to PLAY.bat.",
                    L"Unhollowed", MB_ICONERROR);
        return 1;
    }
    g_ini = at(L"launcher.ini");
    load_settings();

    int argc = 0;
    wchar_t** argv = CommandLineToArgvW(GetCommandLineW(), &argc);
    bool play_now = false;
    for (int i = 1; i < argc; ++i) {
        if (!_wcsicmp(argv[i], L"--play")) play_now = true;
        // Headless checks (from PR #2, huanghuangdaquan-beep): print and exit, no window, nothing started.
        //   --status          whether the game is set up, which exe PLAY would use, dev_flash, AVX2
        //   --print-play-env  the environment PLAY.bat gets, one KEY=VALUE a line
        if (!_wcsicmp(argv[i], L"--status") || !_wcsicmp(argv[i], L"--print-play-env")) {
            wstring text;
            if (!_wcsicmp(argv[i], L"--status")) {
                const bool avx2 = IsProcessorFeaturePresent(40 /* PF_AVX2_INSTRUCTIONS_AVAILABLE */) != 0;
                text = L"root=" + g_root + L"\r\nexe=" + exe_path() + L" (" + (exists(exe_path()) ? L"built" : L"not built") +
                       L")\r\neboot=" + (exists(eboot_path()) ? L"yes" : L"no") +
                       L"\r\ndev_flash=" + (exists(at(L"dev_flash\\sys\\external\\flashMP3.pic")) ? L"yes" : L"no") +
                       L"\r\navx2=" + (avx2 ? L"yes" : L"no") + L"\r\nready=" + (ready_to_play() ? L"yes" : L"no") + L"\r\n";
            } else {
                const wstring env = game_env(g_set);
                for (const wchar_t* p = env.c_str(); *p; p += wcslen(p) + 1) { text += p; text += L"\r\n"; }
            }
            HANDLE out = GetStdHandle(STD_OUTPUT_HANDLE);
            if (!out || out == INVALID_HANDLE_VALUE) {   // started from a console without redirection
                AttachConsole(ATTACH_PARENT_PROCESS);
                out = CreateFileW(L"CONOUT$", GENERIC_WRITE, FILE_SHARE_WRITE, nullptr, OPEN_EXISTING, 0, nullptr);
            }
            const int len = WideCharToMultiByte(CP_UTF8, 0, text.c_str(), (int)text.size(), nullptr, 0, nullptr, nullptr);
            std::string utf8((size_t)len, '\0');
            WideCharToMultiByte(CP_UTF8, 0, text.c_str(), (int)text.size(), utf8.data(), len, nullptr, nullptr);
            DWORD wrote = 0;
            if (out && out != INVALID_HANDLE_VALUE) WriteFile(out, utf8.data(), (DWORD)utf8.size(), &wrote, nullptr);
            LocalFree(argv);
            return 0;
        }
    }
    LocalFree(argv);
    if (play_now) {   // the saved settings, no window
        HANDLE h = start_game(g_set);
        if (!h) return 1;
        WaitForSingleObject(h, INFINITE);
        DWORD code = 0;
        GetExitCodeProcess(h, &code);
        CloseHandle(h);
        show_exit(nullptr, code);
        return (int)code;
    }

    INITCOMMONCONTROLSEX icc{sizeof icc, ICC_STANDARD_CLASSES | ICC_WIN95_CLASSES};
    InitCommonControlsEx(&icc);
    {
        HDC sdc = GetDC(nullptr);
        g_dpi = GetDeviceCaps(sdc, LOGPIXELSY);
        ReleaseDC(nullptr, sdc);
    }
    g_font = make_font(110, nullptr);
    g_font_small = make_font(95, nullptr);
    g_font_serif = make_font(125, L"Georgia");
    g_font_title = make_font(240, L"Georgia");
    g_font_play = make_font(170, L"Georgia");
    g_br_bg = CreateSolidBrush(nx::BG);
    g_br_field = CreateSolidBrush(nx::FIELD);

    WNDCLASSEXW wc{};
    wc.cbSize = sizeof wc;
    wc.lpfnWndProc = wnd_proc;
    wc.hInstance = inst;
    wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    wc.hIcon = LoadIconW(inst, MAKEINTRESOURCEW(1));
    wc.lpszClassName = L"UnhollowedLauncher";
    RegisterClassExW(&wc);
    g_wnd = CreateWindowExW(WS_EX_APPWINDOW, wc.lpszClassName, L"Unhollowed",
                            WS_POPUP | WS_MINIMIZEBOX | WS_SYSMENU | WS_CLIPCHILDREN,
                            CW_USEDEFAULT, CW_USEDEFAULT, S(W_LOG), S(480), nullptr, nullptr, inst, nullptr);
    g_tip = CreateWindowExW(WS_EX_TOPMOST, TOOLTIPS_CLASSW, nullptr, WS_POPUP | TTS_ALWAYSTIP | TTS_NOPREFIX,
                            CW_USEDEFAULT, CW_USEDEFAULT, CW_USEDEFAULT, CW_USEDEFAULT, g_wnd, nullptr, inst, nullptr);
    SendMessageW(g_tip, TTM_SETMAXTIPWIDTH, 0, S(360));
    create_controls();
    // the size the controls need, centred on the work area
    RECT wa;
    SystemParametersInfoW(SPI_GETWORKAREA, 0, &wa, 0);
    const int ww = S(W_LOG), wh = S(g_layout_h);
    SetWindowPos(g_wnd, nullptr, wa.left + (wa.right - wa.left - ww) / 2, wa.top + (wa.bottom - wa.top - wh) / 2,
                 ww, wh, SWP_NOZORDER);
    update_status();
    ShowWindow(g_wnd, show);
    SetFocus(item(ID_PLAY));
    MSG msg;
    while (GetMessageW(&msg, nullptr, 0, 0)) {
        if (IsDialogMessageW(g_wnd, &msg)) continue;
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
    }
    return 0;
}
