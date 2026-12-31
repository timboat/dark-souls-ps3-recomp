// Unhollowed.app -- the one-window installer and launcher of the Dark Souls (BLUS-30782) port on macOS.
//
// Not installed: choose (or drop) your own disc image (a Redump .iso, or the .zip it comes in, or an already decrypted
// .iso) and, for an encrypted image, its disc key (the .dkey next to it is found by itself), click Install. The app checks and, with your OK, installs what the
// build needs (Apple's command-line tools, Homebrew, the Homebrew packages), finds the port's sources (the
// checkout the app sits in or next to, else a clone of the repository in ~/Library/Application Support/Unhollowed/src)
// and runs mac/install.sh there (mac/setup.sh when there is none), showing its "==> <step>" lines as progress.
// A failed or stopped install continues where it stopped the next time.
// Installed: the launcher (modelled on the Demon's Souls port's): the game's banner (from the player's own
// game/PS3_GAME/PIC1.PNG and ICON0.PNG), the play options, PLAY (mac/play.sh with them), Check for updates, Report a problem,
// Controls (keyboard / mouse keys, written to cache/launcher_input.toml for PS3_INPUT_MAP), Folders, a status line and
// Reinstall / Update. Options and the environment play.sh gets:
//   Frame rate 60 / 30 fps         DSR_60FPS=1 / 0
//   Window 1280x720 ... 2560x1440  DSR_SIZE=<w>x<h>, PS3_WINDOW_MODE=windowed; Fullscreen: PS3_WINDOW_MODE=fullscreen
//   Resolution 1x/1.5x/2x/3x       DSR_RES_SCALE=1|1.5|2|3 (play.sh exports it as LD_RES_SCALE)
//   Play movies                    off: DSR_MOVIES=0 (on: unset, play.sh's default: on when FFmpeg is found)
//   Detailed log                   PS3_VERBOSE=1 / 0
//   Input                          PS3_INPUT_MODE=both|controller|keyboard
//   Name                           DSR_NAME (OSK_TEXT cleared so it counts)
//   Extra settings                 NAME=value pairs, set last
// All of them are kept in settings.plist with the install's (the disc image and its key).
//
// Plain AppKit, nothing to install: mac/installer/build.sh builds it with Apple's command-line tools.
// Nothing from the game is in the app; the icon is drawn here.
//
// For tests:
//   --status                       prints what the app detects (sources, install state, prerequisites) and quits
//   --snapshot <png> [--state notinstalled|installing|failed|installed|waiting] [--image <iso>]
//                                  draws the window in that state into a png and quits
//   --install [--exit-after [--snapshot-end <png>]]
//                                  clicks Install at once (with the saved or --image disc image); quits when the run ends,
//                                  exit code 0 when installed. UNHOLLOWED_STEPS="deps venv" passes steps to the script
//   --iconset <dir>                writes the icon's pngs (for iconutil) and quits
//   --snapshot-controls <png>      draws the Controls window into a png and quits
//   --print-play-env               prints the command PLAY runs and the variables it sets or clears (writes the key map; starts nothing)
//   --report-only                  makes the Report a problem zip and prints its path
//   --check-updates [--no-fetch]   prints what Check for updates finds (upstream, behind, ahead, what it offers)
//   UNHOLLOWED_ROOT=<checkout>     use that checkout; UNHOLLOWED_SETTINGS=<plist>, UNHOLLOWED_LOG=<file> move those
//   UNHOLLOWED_REPO / UNHOLLOWED_BRANCH: what is cloned when there is no checkout
//   UNHOLLOWED_SUPPORT=<dir>       in place of ~/Library/Application Support/Unhollowed (the managed clone is <dir>/src)
//   UNHOLLOWED_APP_PATH=<path>     pretend the app is there (tests of the checkout search and App Translocation)
//   --disc-status <iso>            prints what the app reads from an image (decrypted, encrypted, not-ps3, unknown)
#import <Cocoa/Cocoa.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <signal.h>
#include <sys/sysctl.h>
#include <unistd.h>

static NSString* const kDefaultRepo = @"https://github.com/timboat/dark-souls-ps3-recomp.git";
static NSString* const kHomebrewInstall =
    @"/bin/bash -c \"$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)\"";
static const double kGB = 1024.0 * 1024.0 * 1024.0;

static NSString* g_root;      // the checkout installed into (holds mac/setup.sh), or where it is cloned to
static BOOL g_managed;        // g_root is the app's own clone in Application Support (updated with git pull)
static BOOL g_translocated;   // macOS runs the app from a read-only copy (App Translocation) and the original is unknown

static NSFileManager* fm(void) { return NSFileManager.defaultManager; }
static BOOL exists(NSString* p) { return p && [fm() fileExistsAtPath:p]; }
static BOOL is_exec(NSString* p) { return p && [fm() isExecutableFileAtPath:p]; }
static NSString* at(NSString* rel) { return [g_root stringByAppendingPathComponent:rel]; }
static NSString* env(const char* k) { const char* v = getenv(k); return (v && *v) ? @(v) : nil; }
static NSString* short_path(NSString* p) { return p.stringByAbbreviatingWithTildeInPath; }

static NSString* support_dir(void) {   // UNHOLLOWED_SUPPORT: tests
    return env("UNHOLLOWED_SUPPORT") ?: [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/Unhollowed"];
}
static NSString* settings_path(void) { return env("UNHOLLOWED_SETTINGS") ?: [support_dir() stringByAppendingPathComponent:@"settings.plist"]; }
static NSString* log_path(void) {
    return env("UNHOLLOWED_LOG") ?: [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Logs/Unhollowed/install.log"];
}

// ---------------------------------------------------------------------------------------------
// Where the sources are
// ---------------------------------------------------------------------------------------------
// The files that make a folder this port's checkout (several recomp ports share mac/setup.sh + mac/play.sh).
static NSArray<NSString*>* marker_files(void) {
    return @[@"mac/setup.sh", @"mac/play.sh", @"mac/install.sh", @"tools/iso_extract.py", @"tools/install_firmware.py"];
}
static NSArray<NSString*>* missing_markers(NSString* d) {
    NSMutableArray* m = [NSMutableArray array];
    for (NSString* f in marker_files()) if (!exists([d stringByAppendingPathComponent:f])) [m addObject:f];
    return m;
}
static BOOL is_checkout(NSString* d) { return missing_markers(d).count == 0; }
// What an install folder may hold that is the user's (the copied game, saves, the built port): never deleted by the app.
static NSArray<NSString*>* user_data_in(NSString* d) {
    NSMutableArray* m = [NSMutableArray array];
    for (NSString* f in @[@"game", @"hdd0", @"port", @"gamedata"]) if (exists([d stringByAppendingPathComponent:f])) [m addObject:f];
    return m;
}

// App Translocation: a quarantined app opened where it was unpacked (Downloads, say) runs from a random read-only folder
// (/private/var/folders/.../AppTranslocation/<uuid>/d/Unhollowed.app), so the checkout around it is not found from there.
// Security.framework tells the original place (the calls are exported but not in the public headers).
static NSString* app_location(BOOL* unresolved) {
    *unresolved = NO;
    NSString* p = (env("UNHOLLOWED_APP_PATH") ?: NSBundle.mainBundle.bundlePath).stringByStandardizingPath;
    BOOL moved = [p containsString:@"/AppTranslocation/"];
    void* sec = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_LAZY);
    Boolean (*isT)(CFURLRef, bool*, CFErrorRef*) = sec ? dlsym(sec, "SecTranslocateIsTranslocatedURL") : NULL;
    CFURLRef (*orig)(CFURLRef, CFErrorRef*) = sec ? dlsym(sec, "SecTranslocateCreateOriginalPathForURL") : NULL;
    NSURL* u = [NSURL fileURLWithPath:p];
    bool t = false;
    if (isT && isT((__bridge CFURLRef)u, &t, NULL) && t) moved = YES;
    if (!moved) return p;
    if (orig) {
        CFURLRef o = orig((__bridge CFURLRef)u, NULL);
        NSString* op = o ? ((__bridge_transfer NSURL*)o).path.stringByStandardizingPath : nil;
        if (op.length && ![op containsString:@"/AppTranslocation/"] && exists(op.stringByDeletingLastPathComponent)) return op;
    }
    *unresolved = YES;
    return p;
}
static void find_root(void) {
    NSString* e = env("UNHOLLOWED_ROOT");
    if (e) { g_root = e.stringByExpandingTildeInPath.stringByStandardizingPath; g_managed = NO; return; }
    BOOL unresolved = NO;
    NSString* app = app_location(&unresolved);
    // inside a checkout (build.sh puts the app in the checkout's folder) ...
    NSString* d = app;
    for (int up = 0; up < 6 && d.length > 1 && !unresolved; up++) {
        if (is_checkout(d)) { g_root = d; g_managed = NO; return; }
        d = d.stringByDeletingLastPathComponent;
    }
    // ... or next to one (the app and the checkout in the same folder)
    NSString* parent = unresolved ? nil : app.stringByDeletingLastPathComponent;
    for (NSString* n in [[fm() contentsOfDirectoryAtPath:parent error:nil] sortedArrayUsingSelector:@selector(compare:)]) {
        NSString* c = [parent stringByAppendingPathComponent:n];
        if (is_checkout(c)) { g_root = c; g_managed = NO; return; }
    }
    g_root = [support_dir() stringByAppendingPathComponent:@"src"];   // cloned there when installing
    g_managed = YES;
    // Translocated and the original place unknown: the checkout the app came with may well be there, so the app does not
    // make a second install in Application Support; it asks to be moved (unless that install exists already).
    g_translocated = unresolved && !is_checkout(g_root);
}
static BOOL have_sources(void) { return is_checkout(g_root); }

// ---------------------------------------------------------------------------------------------
// Install state
// ---------------------------------------------------------------------------------------------
static BOOL installed(void) {
    return have_sources() && is_exec(at(@"port/build_mac/DarkSoulsRecomp")) && is_exec(at(@"port/build_mac/DarkSoulsRecomp_window")) &&
           exists(at(@"game/PS3_GAME/USRDIR/EBOOT.elf"));
}
static BOOL game_extracted(void) { return have_sources() && exists(at(@"game/.extracted")); }
static BOOL partly_installed(void) {
    return have_sources() && (game_extracted() || exists(at(@".venv")) || exists(at(@"port/.lifted")) || exists(at(@"port/EBOOT.elf")));
}
static pid_t install_running_elsewhere(void) {
    NSString* s = [NSString stringWithContentsOfFile:at(@"logs/install.pid") encoding:NSUTF8StringEncoding error:nil];
    pid_t p = (pid_t)[s intValue];
    return (p > 0 && kill(p, 0) == 0) ? p : 0;
}

// ---------------------------------------------------------------------------------------------
// Prerequisites: the same things mac/setup.sh's deps step looks for, with the PATH the scripts get
// ---------------------------------------------------------------------------------------------
static NSString* brew_prefix(void) {
    for (NSString* p in @[@"/opt/homebrew", @"/usr/local"])
        if (is_exec([p stringByAppendingPathComponent:@"bin/brew"])) return p;
    return nil;
}
static NSArray<NSString*>* tool_path_dirs(void) {
    NSMutableArray* a = [NSMutableArray array];
    NSString* b = brew_prefix();
    if (b) [a addObjectsFromArray:@[[b stringByAppendingPathComponent:@"bin"], [b stringByAppendingPathComponent:@"sbin"]]];
    for (NSString* p in @[@"/opt/homebrew/bin", @"/usr/local/bin", @"/usr/bin", @"/bin", @"/usr/sbin", @"/sbin"])
        if (![a containsObject:p]) [a addObject:p];
    return a;
}
static NSString* tool_path(void) { return [tool_path_dirs() componentsJoinedByString:@":"]; }
static NSString* which(NSString* name) {
    for (NSString* d in tool_path_dirs()) {
        NSString* p = [d stringByAppendingPathComponent:name];
        if (is_exec(p)) return p;
    }
    return nil;
}
static BOOL clt_installed(void) {
    NSTask* t = [NSTask new];
    t.executableURL = [NSURL fileURLWithPath:@"/usr/bin/xcode-select"];
    t.arguments = @[@"-p"];
    NSPipe* p = [NSPipe pipe];
    t.standardOutput = p;
    t.standardError = NSFileHandle.fileHandleWithNullDevice;
    if (![t launchAndReturnError:nil]) return NO;
    NSData* d = [p.fileHandleForReading readDataToEndOfFile];
    [t waitUntilExit];
    if (t.terminationStatus != 0) return NO;
    NSString* dir = [[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding]
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    // git, clang and make are what the install uses from them (Xcode.app counts too)
    return exists([dir stringByAppendingPathComponent:@"usr/bin/git"]) && exists([dir stringByAppendingPathComponent:@"usr/bin/clang"]);
}
static BOOL has_lib(NSString* prefix, NSString* stem) {   // lib/<stem>.dylib or lib/<stem>.<n>.dylib
    NSString* lib = [prefix stringByAppendingPathComponent:@"lib"];
    if (exists([lib stringByAppendingPathComponent:[stem stringByAppendingString:@".dylib"]])) return YES;
    for (NSString* n in [fm() contentsOfDirectoryAtPath:lib error:nil])
        if ([n hasPrefix:[stem stringByAppendingString:@"."]] && [n hasSuffix:@".dylib"]) return YES;
    return NO;
}
static NSString* find_python(void) {
    for (NSString* v in @[@"3.14", @"3.13", @"3.12", @"3.11", @"3.10"]) {
        NSString* p = which([@"python" stringByAppendingString:v]);
        if (p) return p;
    }
    return nil;
}
// The Homebrew formulae the build needs that are not there (only meaningful with Homebrew installed).
static NSArray<NSString*>* missing_packages(void) {
    NSMutableArray* m = [NSMutableArray array];
    NSString* b = brew_prefix() ?: @"/opt/homebrew";
    if (!which(@"cmake")) [m addObject:@"cmake"];
    if (!which(@"ninja")) [m addObject:@"ninja"];
    if (!has_lib(b, @"libSDL2")) [m addObject:@"sdl2"];
    if (!which(@"glslangValidator")) [m addObject:@"glslang"];
    if (!which(@"spirv-cross")) [m addObject:@"spirv-cross"];
    if (!has_lib(b, @"libavcodec")) [m addObject:@"ffmpeg"];
    if (!find_python()) [m addObject:@"python@3.12"];
    if (!which(@"git")) [m addObject:@"git"];
    return m;
}
static NSString* existing_parent(NSString* p) {
    while (p.length > 1 && !exists(p)) p = p.stringByDeletingLastPathComponent;
    return p;
}
// The space df shows as "Avail" (what mac/install.sh and setup.sh check), not the larger "available for important use"
// that counts purgeable files, so the app and the scripts agree.
static double free_bytes(void) {
    NSNumber* n = [fm() attributesOfFileSystemForPath:existing_parent(g_root) error:nil][NSFileSystemFreeSize];
    return n.doubleValue;
}
static unsigned long long file_size(NSString* p) {
    return [[fm() attributesOfItemAtPath:p error:nil] fileSize];
}
// What the install still needs on the disk (mac/install.sh checks the same): game files 4.7 GB, port/ 2.0 GB, toolkit
// and venv 0.1 GB measured, asked for with room for the build; a .zip also needs its unpacked .iso for a while.
static double needed_bytes(NSString* image) {
    if (installed()) return 0;
    double need = 15 * kGB;
    if (game_extracted()) return 7 * kGB;
    if ([image.pathExtension.lowercaseString isEqual:@"zip"]) need += file_size(image) * 1.02;
    return need;
}

// ---------------------------------------------------------------------------------------------
// Disc keys: a Redump .dkey is the 16 key bytes; a text file or the field may hold the 32 hex digits
// ---------------------------------------------------------------------------------------------
static NSString* hex_key_from_text(NSString* s) {
    NSString* t = [[s componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] componentsJoinedByString:@""];
    if ([t.lowercaseString hasPrefix:@"0x"]) t = [t substringFromIndex:2];
    if (t.length != 32) return nil;
    NSCharacterSet* bad = [[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF"] invertedSet];
    return [t rangeOfCharacterFromSet:bad].location == NSNotFound ? t.uppercaseString : nil;
}
static NSString* hex_key_from_file(NSString* path) {
    NSData* d = [NSData dataWithContentsOfFile:path];
    if (!d) return nil;
    if (d.length == 16) {
        NSMutableString* h = [NSMutableString string];
        const unsigned char* b = d.bytes;
        for (int i = 0; i < 16; i++) [h appendFormat:@"%02X", b[i]];
        return h;
    }
    if (d.length > 200) return nil;
    return hex_key_from_text([[NSString alloc] initWithData:d encoding:NSASCIIStringEncoding] ?: @"");
}
static NSString* key_file_next_to(NSString* image) {
    NSString* base = image.stringByDeletingPathExtension;
    for (NSString* ext in @[@"dkey", @"key", @"DKEY", @"KEY"]) {
        NSString* k = [base stringByAppendingPathExtension:ext];
        if (exists(k) && hex_key_from_file(k)) return k;
    }
    NSString* dir = image.stringByDeletingLastPathComponent;
    NSMutableArray* found = [NSMutableArray array];
    for (NSString* n in [fm() contentsOfDirectoryAtPath:dir error:nil])
        if ([n.pathExtension.lowercaseString isEqual:@"dkey"]) [found addObject:[dir stringByAppendingPathComponent:n]];
    return (found.count == 1 && hex_key_from_file(found[0])) ? found[0] : nil;
}

// ---------------------------------------------------------------------------------------------
// Is the image encrypted? The same test as `tools/iso_extract.py <iso> status` (which the app runs when the checkout's
// .venv is there): the first sector of PS3_GAME/USRDIR/EBOOT.BIN is "SCE\0", or lies in one of the plain regions sector 0
// lists (big-endian count at 0, then start/end LBA pairs from offset 8), on a decrypted image. A .zip cannot be read
// without unpacking it: "unknown" (Install is allowed; setup.sh says when a key is needed and the app then asks for it).
// ---------------------------------------------------------------------------------------------
enum { kSect = 2048 };
static uint32_t be32(const unsigned char* b) { return (uint32_t)b[0] << 24 | b[1] << 16 | b[2] << 8 | b[3]; }
static uint32_t le32(const unsigned char* b) { return (uint32_t)b[3] << 24 | b[2] << 16 | b[1] << 8 | b[0]; }
static BOOL read_at(int fd, uint64_t off, void* buf, size_t n) { return pread(fd, buf, n, (off_t)off) == (ssize_t)n; }
// the directory record called `name` (no ";1", any case) in the directory at extent/size; NO when there is none
static BOOL find_record(int fd, uint32_t ext, uint32_t size, NSString* name, uint32_t* oext, uint32_t* osize) {
    if (size == 0 || size > (4u << 20)) return NO;
    NSMutableData* d = [NSMutableData dataWithLength:size];
    unsigned char* b = d.mutableBytes;
    if (!read_at(fd, ext * kSect, b, size)) return NO;
    for (uint32_t i = 0; i < size;) {
        uint32_t L = b[i];
        if (L == 0) { i = (i / (uint32_t)kSect + 1) * (uint32_t)kSect; continue; }
        if (L < 34 || i + L > size || 33u + b[i + 32] > L) return NO;
        NSString* n = [[NSString alloc] initWithBytes:b + i + 33 length:b[i + 32] encoding:NSISOLatin1StringEncoding];
        n = [n componentsSeparatedByString:@";"].firstObject;
        if (n && [n caseInsensitiveCompare:name] == NSOrderedSame) { *oext = le32(b + i + 2); *osize = le32(b + i + 10); return YES; }
        i += L;
    }
    return NO;
}
static NSString* disc_status_native(NSString* iso) {
    int fd = open(iso.fileSystemRepresentation, O_RDONLY);
    if (fd < 0) return @"unknown";
    NSString* r = @"not-ps3";
    unsigned char s0[kSect], s1[kSect], pvd[kSect], eb[4];
    uint32_t ext = 0, size = 0;
    if (read_at(fd, 0, s0, kSect) && read_at(fd, kSect, s1, kSect) && read_at(fd, 16 * kSect, pvd, kSect) &&
        !memcmp(pvd + 1, "CD001", 5) && !memcmp(s1, "PlayStation3", 12)) {
        ext = le32(pvd + 156 + 2); size = le32(pvd + 156 + 10);
        BOOL ok = YES;
        for (NSString* part in @[@"PS3_GAME", @"USRDIR", @"EBOOT.BIN"]) if (ok) ok = find_record(fd, ext, size, part, &ext, &size);
        if (ok && read_at(fd, ext * kSect, eb, 4)) {
            uint32_t n = be32(s0);
            BOOL plain = !memcmp(eb, "SCE\0", 4);
            for (uint32_t i = 0; i < n && !plain && 16 + i * 8 <= kSect; i++)
                if (be32(s0 + 8 + i * 8) <= ext && ext <= be32(s0 + 12 + i * 8)) plain = YES;
            r = plain ? @"decrypted" : @"encrypted";
        }
    }
    close(fd);
    return r;
}
// Off the main thread (it reads the image): decrypted, encrypted, not-ps3, or unknown.
static NSString* disc_status(NSString* image) {
    BOOL dir = NO;
    if (![fm() fileExistsAtPath:image isDirectory:&dir] || dir) return @"unknown";
    if (![image.pathExtension.lowercaseString isEqual:@"iso"]) return @"unknown";
    NSString* py = at(@".venv/bin/python"), *tool = at(@"tools/iso_extract.py");
    if (is_exec(py) && exists(tool)) {
        NSTask* t = [NSTask new];
        t.executableURL = [NSURL fileURLWithPath:py];
        t.arguments = @[tool, image, @"status"];
        NSPipe* p = [NSPipe pipe];
        t.standardOutput = p;
        t.standardError = NSFileHandle.fileHandleWithNullDevice;
        t.standardInput = NSFileHandle.fileHandleWithNullDevice;
        if ([t launchAndReturnError:nil]) {
            NSData* d = [p.fileHandleForReading readDataToEndOfFile];
            [t waitUntilExit];
            NSString* w = [[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding]
                           stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            if ([@[@"decrypted", @"encrypted", @"not-ps3"] containsObject:w]) return w;
        }
    }
    return disc_status_native(image);
}

// ---------------------------------------------------------------------------------------------
// Settings (a small plist)
// ---------------------------------------------------------------------------------------------
// The launcher's choices (keys: fps60, movies, size, res, log, input, name, extra, controls) and the install's (image, key).
static NSMutableDictionary* g_set;
static NSArray<NSString*>* kSizes;          // DSR_SIZE values, then "fullscreen" (PS3_WINDOW_MODE=fullscreen)
static NSArray<NSString*>* kResScales;      // DSR_RES_SCALE values
static NSArray<NSString*>* kInputModes;     // PS3_INPUT_MODE values
static void load_tables(void) {
    kSizes = @[@"1280x720", @"1600x900", @"1920x1080", @"2560x1440", @"fullscreen"];
    kResScales = @[@"1", @"1.5", @"2", @"3"];
    kInputModes = @[@"both", @"controller", @"keyboard"];
}
static void load_keys(void);
static void load_settings(void) {
    load_tables();
    g_set = [NSMutableDictionary dictionaryWithContentsOfFile:settings_path()] ?: [NSMutableDictionary dictionary];
    if (!g_set[@"fps60"]) g_set[@"fps60"] = @YES;
    if (!g_set[@"movies"]) g_set[@"movies"] = @YES;
    if (![g_set[@"size"] isKindOfClass:NSString.class] || ![g_set[@"size"] length]) g_set[@"size"] = @"1280x720";
    if (![kResScales containsObject:g_set[@"res"]]) g_set[@"res"] = @"1";
    if (!g_set[@"log"]) g_set[@"log"] = @NO;
    if (![kInputModes containsObject:g_set[@"input"]]) g_set[@"input"] = @"both";
    if (![g_set[@"name"] isKindOfClass:NSString.class]) g_set[@"name"] = @"";
    if (![g_set[@"extra"] isKindOfClass:NSString.class]) g_set[@"extra"] = @"";
    load_keys();
}
static void save_settings(void) {
    [fm() createDirectoryAtPath:settings_path().stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    [g_set writeToFile:settings_path() atomically:YES];
}

// ---------------------------------------------------------------------------------------------
// Keyboard and mouse bindings: settings.plist "controls" = {<action>: "<KEY>[+<KEY>]"} (no entry = the default,
// "" = unbound), the Demon's Souls launcher's action and key names. The game gets them as a PS3_INPUT_MAP file
// (cache/launcher_input.toml, the format of mac/input.toml: libs/input/pad_input_map.h) written before every Play.
// ---------------------------------------------------------------------------------------------
typedef struct { const char* name; const char* label; const char* def; const char* ps3; } Action;
static const Action ACTIONS[] = {   // the defaults are mac/input.toml's
    {"move_forward", "Move forward", "W", "ls_up"}, {"move_back", "Move back", "S", "ls_down"},
    {"move_left", "Move left", "A", "ls_left"}, {"move_right", "Move right", "D", "ls_right"},
    {"camera_up", "Camera up", "I", "rs_up"}, {"camera_down", "Camera down", "K", "rs_down"},
    {"camera_left", "Camera left", "J", "rs_left"}, {"camera_right", "Camera right", "L", "rs_right"},
    {"attack", "Attack (R1)", "LMB", "r1"}, {"strong_attack", "Strong attack (R2)", "SHIFT", "r2"},
    {"block", "Block (L1)", "RMB", "l1"}, {"parry", "Parry (L2)", "CTRL", "l2"},
    {"roll", "Roll / back (Circle)", "SPACE", "circle"}, {"interact", "Interact (Cross)", "E", "cross"},
    {"two_hand", "Two-hand / switch (Triangle)", "F", "triangle"}, {"use_item", "Use item (Square)", "R", "square"},
    {"lock_on", "Lock on (R3)", "TAB+MMB", "r3"}, {"l3", "L3", "", "l3"},
    {"dpad_up", "Switch spell (D-pad up)", "UP", "up"}, {"dpad_down", "Switch item (D-pad down)", "DOWN", "down"},
    {"dpad_left", "Left weapon (D-pad left)", "LEFT", "left"}, {"dpad_right", "Right weapon (D-pad right)", "RIGHT", "right"},
    {"start", "Menu (Start)", "ENTER", "start"}, {"select", "Gestures (Select)", "BACK", "select"},
};
enum { N_ACTIONS = (int)(sizeof ACTIONS / sizeof *ACTIONS) };
static NSString* g_keys[N_ACTIONS][2];   // key names; @"" = none

// name = the launcher's key name, code = the Mac key code (-1: a mouse button), toml = its name in
// libs/input/pad_input_map.h, label = what a slot shows (0: the name).
typedef struct { const char* name; int code; const char* toml; const char* label; } KeyDef;
static const KeyDef KEYDEFS[] = {
    {"A", 0x00, "A", 0}, {"S", 0x01, "S", 0}, {"D", 0x02, "D", 0}, {"F", 0x03, "F", 0}, {"H", 0x04, "H", 0},
    {"G", 0x05, "G", 0}, {"Z", 0x06, "Z", 0}, {"X", 0x07, "X", 0}, {"C", 0x08, "C", 0}, {"V", 0x09, "V", 0},
    {"B", 0x0B, "B", 0}, {"Q", 0x0C, "Q", 0}, {"W", 0x0D, "W", 0}, {"E", 0x0E, "E", 0}, {"R", 0x0F, "R", 0},
    {"Y", 0x10, "Y", 0}, {"T", 0x11, "T", 0}, {"1", 0x12, "1", 0}, {"2", 0x13, "2", 0}, {"3", 0x14, "3", 0},
    {"4", 0x15, "4", 0}, {"6", 0x16, "6", 0}, {"5", 0x17, "5", 0}, {"9", 0x19, "9", 0}, {"7", 0x1A, "7", 0},
    {"8", 0x1C, "8", 0}, {"0", 0x1D, "0", 0}, {"O", 0x1F, "O", 0}, {"U", 0x20, "U", 0}, {"I", 0x22, "I", 0},
    {"P", 0x23, "P", 0}, {"L", 0x25, "L", 0}, {"J", 0x26, "J", 0}, {"K", 0x28, "K", 0}, {"N", 0x2D, "N", 0},
    {"M", 0x2E, "M", 0},
    {"SHIFT", 0x38, "Shift", "Shift"}, {"RSHIFT", 0x3C, "RightShift", "Right Shift"},
    {"CTRL", 0x3B, "Control", "Control"}, {"RCTRL", 0x3E, "RightControl", "Right Control"},
    {"ALT", 0x3A, "Option", "Option"}, {"RALT", 0x3D, "RightOption", "Right Option"},
    {"SPACE", 0x31, "Space", "Space"}, {"TAB", 0x30, "Tab", "Tab"}, {"ENTER", 0x24, "Return, KeypadEnter", "Return"},
    {"ENTER", 0x4C, "Return, KeypadEnter", "Return"}, {"BACK", 0x33, "Backspace", "Delete"},
    {"UP", 0x7E, "Up", "Up"}, {"DOWN", 0x7D, "Down", "Down"}, {"LEFT", 0x7B, "Left", "Left"}, {"RIGHT", 0x7C, "Right", "Right"},
    {"DEL", 0x75, "ForwardDelete", "Fwd Delete"}, {"HOME", 0x73, "Home", "Home"}, {"END", 0x77, "End", "End"},
    {"PGUP", 0x74, "PageUp", "Page Up"}, {"PGDN", 0x79, "PageDown", "Page Down"},
    {"F2", 0x78, "F2", 0}, {"F3", 0x63, "F3", 0}, {"F4", 0x76, "F4", 0}, {"F5", 0x60, "F5", 0},
    {"F6", 0x61, "F6", 0}, {"F7", 0x62, "F7", 0}, {"F10", 0x6D, "F10", 0},
    {"NUM0", 0x52, "Keypad0", "Num 0"}, {"NUM1", 0x53, "Keypad1", "Num 1"}, {"NUM2", 0x54, "Keypad2", "Num 2"},
    {"NUM3", 0x55, "Keypad3", "Num 3"}, {"NUM4", 0x56, "Keypad4", "Num 4"}, {"NUM5", 0x57, "Keypad5", "Num 5"},
    {"NUM6", 0x58, "Keypad6", "Num 6"}, {"NUM7", 0x59, "Keypad7", "Num 7"}, {"NUM8", 0x5B, "Keypad8", "Num 8"},
    {"NUM9", 0x5C, "Keypad9", "Num 9"},
    {"MINUS", 0x1B, "Minus", "-"}, {"EQUALS", 0x18, "Equal", "="}, {"LBRACKET", 0x21, "LeftBracket", "["},
    {"RBRACKET", 0x1E, "RightBracket", "]"}, {"BACKSLASH", 0x2A, "Backslash", "\\"}, {"SEMICOLON", 0x29, "Semicolon", ";"},
    {"QUOTE", 0x27, "Quote", "'"}, {"COMMA", 0x2B, "Comma", ","}, {"PERIOD", 0x2F, "Period", "."},
    {"SLASH", 0x2C, "Slash", "/"}, {"GRAVE", 0x32, "Grave", "`"},
    {"LMB", -1, "Left", "Left mouse"}, {"RMB", -1, "Right", "Right mouse"}, {"MMB", -1, "Middle", "Middle mouse"},
    {"MB4", -1, "Button4", "Mouse 4"}, {"MB5", -1, "Button5", "Mouse 5"},
};
enum { N_KEYDEFS = (int)(sizeof KEYDEFS / sizeof *KEYDEFS) };

static const KeyDef* keydef_named(NSString* name) {
    for (int i = 0; i < N_KEYDEFS; i++)
        if ([name isEqualToString:@(KEYDEFS[i].name)]) return &KEYDEFS[i];
    return NULL;
}
static NSString* key_name_of_code(int code) {   // nil = not a key the game takes
    for (int i = 0; i < N_KEYDEFS; i++)
        if (KEYDEFS[i].code == code) return @(KEYDEFS[i].name);
    return nil;
}
static NSString* key_label(NSString* name) {
    if (!name.length) return @"-";
    const KeyDef* k = keydef_named(name);
    return (k && k->label) ? @(k->label) : name;
}
static void split_keys(NSString* v, NSString* __strong out[2]) {
    out[0] = out[1] = @"";
    int n = 0;
    for (NSString* p in [v.uppercaseString componentsSeparatedByString:@"+"]) {
        NSString* t = [p stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (t.length && n < 2 && keydef_named(t)) out[n++] = t;
    }
}
static NSString* join_keys(NSString* __strong k[2]) {
    if (!k[0].length) return k[1];
    return k[1].length ? [NSString stringWithFormat:@"%@+%@", k[0], k[1]] : k[0];
}
static void default_keys(void) { for (int a = 0; a < N_ACTIONS; a++) split_keys(@(ACTIONS[a].def), g_keys[a]); }
static void load_keys(void) {
    NSDictionary* c = [g_set[@"controls"] isKindOfClass:NSDictionary.class] ? g_set[@"controls"] : nil;
    for (int a = 0; a < N_ACTIONS; a++) {
        id v = c[@(ACTIONS[a].name)];
        split_keys([v isKindOfClass:NSString.class] ? v : @(ACTIONS[a].def), g_keys[a]);
    }
}
static void save_keys(void) {
    NSMutableDictionary* c = [NSMutableDictionary dictionary];
    for (int a = 0; a < N_ACTIONS; a++) c[@(ACTIONS[a].name)] = join_keys(g_keys[a]);
    g_set[@"controls"] = c;
    save_settings();
}

// The bindings as a PS3_INPUT_MAP file. The [mouse] section (camera, sensitivity, invert) is mac/input.toml's as it is,
// so edits there still count.
static NSString* input_map_path(void) { return at(@"cache/launcher_input.toml"); }
static NSString* write_input_map(void) {
    NSMutableString* kb = [NSMutableString stringWithString:@"[keyboard]\n"], *mb = [NSMutableString stringWithString:@"\n[mouse_buttons]\n"];
    for (int a = 0; a < N_ACTIONS; a++) {
        NSMutableArray<NSString*>* keys = [NSMutableArray array], *buttons = [NSMutableArray array];
        for (int k = 0; k < 2; k++) {
            const KeyDef* d = keydef_named(g_keys[a][k]);
            if (d) [(d->code < 0 ? buttons : keys) addObject:@(d->toml)];
        }
        if (!strcmp(ACTIONS[a].ps3, "up")) [buttons addObject:@"WheelUp"];       // the wheel switches spells / items,
        if (!strcmp(ACTIONS[a].ps3, "down")) [buttons addObject:@"WheelDown"];   // as in mac/input.toml
        [kb appendFormat:@"%-8s = \"%@\"\n", ACTIONS[a].ps3, [keys componentsJoinedByString:@", "]];
        [mb appendFormat:@"%-8s = \"%@\"\n", ACTIONS[a].ps3, [buttons componentsJoinedByString:@", "]];
    }
    NSString* mouse = @"\n[mouse]\ncamera      = true\nsensitivity = 1.0\ninvert_x    = false\ninvert_y    = false\ndeadzone    = 30\ncapture     = true\n";
    NSString* base = [NSString stringWithContentsOfFile:at(@"mac/input.toml") encoding:NSUTF8StringEncoding error:nil];
    NSRange m = base ? [base rangeOfString:@"\n[mouse]"] : NSMakeRange(NSNotFound, 0);
    if (m.location != NSNotFound) {
        NSString* rest = [base substringFromIndex:m.location + 1];
        NSRange next = [rest rangeOfString:@"\n[" options:0 range:NSMakeRange(1, rest.length - 1)];
        mouse = [@"\n" stringByAppendingString:next.location == NSNotFound ? rest : [rest substringToIndex:next.location + 1]];
    }
    NSString* text = [NSString stringWithFormat:@"# Written by Unhollowed.app before every Play from the keys in its Controls window (settings.plist).\n"
                                                @"# Change them there; the [mouse] settings below come from mac/input.toml.\n\n%@%@%@", kb, mb, mouse];
    [fm() createDirectoryAtPath:at(@"cache") withIntermediateDirectories:YES attributes:nil error:nil];
    return [text writeToFile:input_map_path() atomically:YES encoding:NSUTF8StringEncoding error:nil] ? input_map_path() : nil;
}

// "NAME=value NAME=value": the Extra settings box. Names are letters, digits and _.
static BOOL parse_extra(NSString* text, NSMutableArray<NSArray<NSString*>*>* out, NSString** bad) {
    NSCharacterSet* ok = [NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_"];
    for (NSString* tok in [text componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]) {
        if (!tok.length) continue;
        NSRange eq = [tok rangeOfString:@"="];
        BOOL good = eq.location != NSNotFound && eq.location > 0 &&
                    [[tok substringToIndex:eq.location] stringByTrimmingCharactersInSet:ok].length == 0;
        if (!good) { if (bad) *bad = tok; return NO; }
        [out addObject:@[[tok substringToIndex:eq.location], [tok substringFromIndex:eq.location + 1]]];
    }
    return YES;
}
// The character name (OSK_TEXT through DSR_NAME): letters, digits and spaces, up to 16. nil = fine.
static NSString* name_problem(NSString* n) {
    n = [n stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (n.length > 16) return @"The name is longer than 16 characters.";
    NSCharacterSet* ok = [NSCharacterSet characterSetWithCharactersInString:
                          @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789 "];
    if ([n rangeOfCharacterFromSet:ok.invertedSet].location != NSNotFound) return @"The name can have letters (A-Z), digits and spaces only.";
    return nil;
}
static BOOL have_ffmpeg(void) {
    if (env("PS3RECOMP_FFMPEG_AVCODEC")) return YES;
    for (NSString* p in @[@"/opt/homebrew", @"/usr/local"]) if (has_lib(p, @"libavcodec")) return YES;
    return NO;
}

// The environment mac/play.sh gets: the app's own with the choices on top. Every one is set or cleared, so a variable
// left over in the session does not change what the window says. Extra settings are set last and win.
static NSMutableDictionary<NSString*, NSString*>* play_env(BOOL write_map) {
    NSMutableDictionary* e = [NSProcessInfo.processInfo.environment mutableCopy];
    e[@"PATH"] = tool_path();
    e[@"DSR_60FPS"] = [g_set[@"fps60"] boolValue] ? @"1" : @"0";
    NSString* size = g_set[@"size"];
    if ([size isEqual:@"fullscreen"]) { e[@"PS3_WINDOW_MODE"] = @"fullscreen"; e[@"DSR_SIZE"] = @"1280x720"; }   // the size after Cmd+F
    else { e[@"PS3_WINDOW_MODE"] = @"windowed"; e[@"DSR_SIZE"] = size; }
    [e removeObjectForKey:@"LD_RES_SCALE"];   // play.sh makes it from DSR_RES_SCALE
    e[@"DSR_RES_SCALE"] = g_set[@"res"];
    if ([g_set[@"movies"] boolValue]) [e removeObjectForKey:@"DSR_MOVIES"]; else e[@"DSR_MOVIES"] = @"0";   // on = when FFmpeg is found
    e[@"PS3_VERBOSE"] = [g_set[@"log"] boolValue] ? @"1" : @"0";
    e[@"PS3_INPUT_MODE"] = g_set[@"input"];
    NSString* name = [g_set[@"name"] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    [e removeObjectForKey:@"OSK_TEXT"];       // it would win over DSR_NAME
    if (name.length) e[@"DSR_NAME"] = name; else [e removeObjectForKey:@"DSR_NAME"];
    NSString* map = write_map ? write_input_map() : input_map_path();
    if (map) e[@"PS3_INPUT_MAP"] = map; else [e removeObjectForKey:@"PS3_INPUT_MAP"];
    NSMutableArray<NSArray<NSString*>*>* extra = [NSMutableArray array];
    parse_extra(g_set[@"extra"], extra, NULL);
    for (NSArray<NSString*>* kv in extra) {
        e[kv[0]] = kv[1];
        // play.sh takes DSR_RES_SCALE over LD_RES_SCALE: an LD_RES_SCALE typed here should still win
        if ([kv[0] isEqual:@"LD_RES_SCALE"]) e[@"DSR_RES_SCALE"] = kv[1];
    }
    return e;
}

// ---------------------------------------------------------------------------------------------
// Small synchronous runs (git, zip, sysctl) for the launcher
// ---------------------------------------------------------------------------------------------
static BOOL run_tool(NSString* exe, NSArray<NSString*>* args, NSDictionary* extra_env, NSTimeInterval timeout, NSString** out) {
    NSTask* t = [NSTask new];
    t.executableURL = [NSURL fileURLWithPath:exe];
    t.arguments = args;
    if (exists(g_root)) t.currentDirectoryURL = [NSURL fileURLWithPath:g_root];
    NSMutableDictionary* e = [NSProcessInfo.processInfo.environment mutableCopy];
    e[@"PATH"] = tool_path();
    [e addEntriesFromDictionary:extra_env ?: @{}];
    t.environment = e;
    NSPipe* pipe = [NSPipe pipe];
    t.standardOutput = pipe;
    t.standardError = pipe;
    t.standardInput = NSFileHandle.fileHandleWithNullDevice;
    if (![t launchAndReturnError:nil]) { if (out) *out = @""; return NO; }
    NSMutableData* data = [NSMutableData data];
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        [data appendData:[pipe.fileHandleForReading readDataToEndOfFile]];
        dispatch_semaphore_signal(done);
    });
    BOOL timed_out = dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(timeout * NSEC_PER_SEC))) != 0;
    if (timed_out) { [t terminate]; dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC)); }
    [t waitUntilExit];
    if (out) *out = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @""
                     stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return !timed_out && t.terminationStatus == 0;
}
static NSString* git_exe(void) { return which(@"git") ?: @"/usr/bin/git"; }
static NSString* sysctl_string(const char* name) {
    char buf[256] = {0};
    size_t n = sizeof buf - 1;
    return sysctlbyname(name, buf, &n, NULL, 0) == 0 ? @(buf) : @"?";
}
// The version line: the app's version, and the checkout's branch and commit when it is a git checkout.
static NSString* port_version(void) {
    static NSString* v;
    if (v) return v;
    NSString* app = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    NSMutableArray* parts = [NSMutableArray array];
    if (app.length && ![app isEqual:@"0"]) [parts addObject:[@"v" stringByAppendingString:app]];
    NSString* branch = nil, *commit = nil;
    if (exists(at(@".git")) && run_tool(git_exe(), @[@"rev-parse", @"--short", @"HEAD"], nil, 10, &commit) && commit.length) {
        if (run_tool(git_exe(), @[@"rev-parse", @"--abbrev-ref", @"HEAD"], nil, 10, &branch) && branch.length && ![branch isEqual:@"HEAD"])
            [parts addObject:[NSString stringWithFormat:@"%@ %@", branch, commit]];
        else [parts addObject:commit];
    }
    v = parts.count ? [parts componentsJoinedByString:@" · "] : @"";
    return v;
}
static NSString* game_log_dir(void) { return env("DSR_LOG_DIR") ?: at(@"logs"); }
static NSString* saves_dir(void) {
    return [env("PS3_GAMEDATA_ROOT") ?: at(@"gamedata") stringByAppendingPathComponent:@"dev_hdd0/home/00000001/savedata"];
}

// ---------------------------------------------------------------------------------------------
// Report a problem: tools/make_report.py (what mac/report.command runs too) once the install's Python is there. Without
// it (an install that stopped early): logs/report_<date>.zip with the first and last 400 lines of the game's two logs, of
// the install log and of play.sh's output, this Mac, the version and the settings. The user's and the Mac's names and the
// home folder are taken out.
// ---------------------------------------------------------------------------------------------
static NSString* make_report(NSString** why) {
    NSString* py = at(@".venv/bin/python"), *tool = at(@"tools/make_report.py");
    if (is_exec(py) && exists(tool)) {
        NSMutableDictionary* pe = play_env(NO);
        pe[@"PYTHONUTF8"] = @"1";
        pe[@"DSR_LOG_DIR"] = game_log_dir();
        NSString* out = nil;
        if (run_tool(py, @[tool, @"--no-open"], pe, 400, &out)) {
            NSString* zip = [out componentsSeparatedByString:@"\n"].lastObject;   // the last line it prints
            if ([zip hasSuffix:@".zip"] && exists(zip)) return zip;
        }
    }
    NSString* err = [game_log_dir() stringByAppendingPathComponent:@"last_run_err.txt"];
    if (!exists(err) && !exists(log_path())) { if (why) *why = @"There is no log yet: play once first (logs/last_run_err.txt)."; return nil; }
    NSDateFormatter* f = [NSDateFormatter new];
    f.dateFormat = @"yyyyMMdd_HHmmss";
    NSString* stamp = [f stringFromDate:NSDate.date];
    NSString* dir = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"unhollowed_report_" stringByAppendingString:stamp]];
    [fm() createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString* home = NSHomeDirectory(), *user = NSUserName(), *full = NSFullUserName();
    NSString* charName = [g_set[@"name"] isKindOfClass:NSString.class] ? g_set[@"name"] : @"";   // the launcher's character name
    NSString* (^scrub)(NSString*) = ^NSString*(NSString* s) {
        if (charName.length > 1) s = [s stringByReplacingOccurrencesOfString:charName withString:@"<name>"];
        s = [s stringByReplacingOccurrencesOfString:home withString:@"~"];
        if (full.length > 2) s = [s stringByReplacingOccurrencesOfString:full withString:@"<user>"];
        for (NSString* host in @[NSHost.currentHost.localizedName ?: @"", NSProcessInfo.processInfo.hostName ?: @""]) {
            NSString* h = [host hasSuffix:@".local"] ? host.stringByDeletingPathExtension : host;
            if (h.length > 2) s = [s stringByReplacingOccurrencesOfString:h withString:@"<computer>"];
        }
        s = [s stringByReplacingOccurrencesOfString:@"(typed |Initial text: |username=)\"[^\n]*\""   // the character name
                                         withString:@"$1\"<name>\"" options:NSRegularExpressionSearch range:NSMakeRange(0, s.length)];
        return user.length ? [s stringByReplacingOccurrencesOfString:user withString:@"<user>"] : s;
    };
    void (^put)(NSString*, NSString*) = ^(NSString* name, NSString* text) {
        [scrub(text) writeToFile:[dir stringByAppendingPathComponent:name] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    };
    NSArray* logs = @[@[@"game_err", err], @[@"game_out", [game_log_dir() stringByAppendingPathComponent:@"last_run_out.txt"]],
                      @[@"play_sh", at(@"logs/launcher_play.txt")], @[@"install", log_path()]];
    for (NSArray* l in logs) {
        NSData* d = [NSData dataWithContentsOfFile:l[1]];
        if (!d) continue;
        NSString* text = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] ?: [[NSString alloc] initWithData:d encoding:NSISOLatin1StringEncoding];
        NSArray<NSString*>* lines = [text componentsSeparatedByString:@"\n"];
        NSUInteger n = lines.count, keep = 400;
        put([NSString stringWithFormat:@"%@_head.txt", l[0]], [[lines subarrayWithRange:NSMakeRange(0, MIN(n, keep))] componentsJoinedByString:@"\n"]);
        if (n > keep) {
            NSUInteger from = MAX(keep, n - keep);
            put([NSString stringWithFormat:@"%@_tail.txt", l[0]], [[lines subarrayWithRange:NSMakeRange(from, n - from)] componentsJoinedByString:@"\n"]);
        }
    }
    NSMutableString* sys = [NSMutableString string];
    uint64_t mem = 0;
    size_t ml = sizeof mem;
    sysctlbyname("hw.memsize", &mem, &ml, NULL, 0);
    NSScreen* sc = NSScreen.mainScreen;
    [sys appendFormat:@"macOS %@\n", NSProcessInfo.processInfo.operatingSystemVersionString];
    [sys appendFormat:@"Mac: %@, %@, %llu GB, %ld cores\n", sysctl_string("hw.model"), sysctl_string("machdep.cpu.brand_string"), mem >> 30,
                      (long)NSProcessInfo.processInfo.activeProcessorCount];
    if (sc) [sys appendFormat:@"Screen: %.0fx%.0f points, scale %.0f, up to %ld Hz\n", sc.frame.size.width, sc.frame.size.height,
                              sc.backingScaleFactor, (long)sc.maximumFramesPerSecond];
    [sys appendFormat:@"Unhollowed: %@\nFolder: %@\nFFmpeg: %@\n", port_version(), g_root, have_ffmpeg() ? @"found" : @"not found"];
    NSMutableDictionary* s = [g_set mutableCopy];
    [s removeObjectForKey:@"key"];   // the disc key stays private
    if ([s[@"name"] length]) s[@"name"] = @"<name>";   // and so does the character name (people use their own)
    if (s[@"image"]) s[@"image"] = [s[@"image"] lastPathComponent];
    [sys appendFormat:@"\nSettings:\n%@\n", s];
    NSMutableArray* envLines = [NSMutableArray array];
    NSDictionary* pe = play_env(NO);
    for (NSString* k in @[@"DSR_60FPS", @"DSR_SIZE", @"PS3_WINDOW_MODE", @"DSR_RES_SCALE", @"DSR_MOVIES", @"PS3_VERBOSE", @"PS3_INPUT_MODE"])
        [envLines addObject:[NSString stringWithFormat:@"%@=%@", k, pe[k] ?: @"(unset)"]];
    [sys appendFormat:@"\nPlay environment: %@\n", [envLines componentsJoinedByString:@" "]];
    put(@"system.txt", sys);
    [fm() createDirectoryAtPath:at(@"logs") withIntermediateDirectories:YES attributes:nil error:nil];
    NSString* zip = at([NSString stringWithFormat:@"logs/report_%@.zip", stamp]);
    NSMutableArray<NSString*>* args = [@[@"-j", @"-q", zip] mutableCopy];
    for (NSString* n in [fm() contentsOfDirectoryAtPath:dir error:nil] ?: @[]) [args addObject:[dir stringByAppendingPathComponent:n]];
    BOOL ok = run_tool(@"/usr/bin/zip", args, nil, 60, NULL);
    [fm() removeItemAtPath:dir error:nil];
    if (!ok) { if (why) *why = @"Could not make the zip."; return nil; }
    return zip;
}

// ---------------------------------------------------------------------------------------------
// Check for updates: only a git checkout without changes of its own is updated (git pull --ff-only, then mac/install.sh
// in the install view). Keys: error (a reason no update can be offered: says what to do), upstream, behind, ahead, log.
// ---------------------------------------------------------------------------------------------
static NSDictionary* update_check(BOOL fetch) {
    NSMutableDictionary* r = [NSMutableDictionary dictionary];
    if (!exists(at(@".git"))) {
        r[@"error"] = @"This folder is not a git checkout, so the app cannot update it by itself. Download the newest Unhollowed, "
                      @"or use Reinstall / Update to rebuild what is here.";
        return r;
    }
    NSString* dirty = nil, *up = nil, *out = nil, *n = nil;
    if (!run_tool(git_exe(), @[@"status", @"--porcelain", @"--untracked-files=no"], nil, 30, &dirty)) {
        r[@"error"] = [@"git could not read this folder: " stringByAppendingString:dirty ?: @""];
        return r;
    }
    if (dirty.length) {
        NSArray* files = [dirty componentsSeparatedByString:@"\n"];
        r[@"error"] = [NSString stringWithFormat:@"This folder has changes of its own (%lu edited file%s), so the app does not update it. "
                       @"Keep or undo them with git yourself, then in Terminal, in %@: git pull --ff-only && mac/install.sh",
                       (unsigned long)files.count, files.count == 1 ? "" : "s", short_path(g_root)];
        r[@"dirty"] = dirty;
        return r;
    }
    // deps/ps3recomp is its own clone (ignored by the top-level git), and an update that changes the patches makes
    // setup.sh check it out again: edits there that the committed patch does not hold would be lost
    if (exists(at(@"deps/ps3recomp/.git")) && exists(at(@"tools/regen_runtime_patch.sh"))) {
        NSString* dout = nil;
        if (!run_tool(@"/bin/bash", @[at(@"tools/regen_runtime_patch.sh"), @"--check"], nil, 300, &dout)) {
            r[@"error"] = [NSString stringWithFormat:@"The toolkit folder (deps/ps3recomp) has changes of its own that are not in "
                           @"patches/darksouls-runtime.patch, and an update could replace them. Save them first "
                           @"(tools/regen_runtime_patch.sh, then commit), then check again.\n\n%@", dout ?: @""];
            r[@"dirty"] = dout ?: @"";
            return r;
        }
    }
    if (!run_tool(git_exe(), @[@"rev-parse", @"--abbrev-ref", @"--symbolic-full-name", @"@{u}"], nil, 10, &up) || !up.length) {
        r[@"error"] = @"This checkout's branch follows no branch on GitHub (no upstream), so there is nothing to compare with. "
                      @"Set one with git branch --set-upstream-to, or update it with git yourself.";
        return r;
    }
    r[@"upstream"] = up;
    if (fetch) {
        NSDictionary* genv = @{@"GIT_TERMINAL_PROMPT": @"0", @"GIT_HTTP_LOW_SPEED_LIMIT": @"1000", @"GIT_HTTP_LOW_SPEED_TIME": @"20"};
        if (!run_tool(git_exe(), @[@"fetch", @"--quiet"], genv, 90, &out)) {   // the branch's own remote
            r[@"error"] = [@"Could not reach GitHub (git fetch). " stringByAppendingString:out ?: @""];
            return r;
        }
    }
    run_tool(git_exe(), @[@"rev-list", @"--count", @"HEAD..@{u}"], nil, 20, &n); r[@"behind"] = @(n.intValue);
    run_tool(git_exe(), @[@"rev-list", @"--count", @"@{u}..HEAD"], nil, 20, &n); r[@"ahead"] = @(n.intValue);
    if ([r[@"behind"] intValue] > 0) {
        run_tool(git_exe(), @[@"log", @"--format=- %s", @"-n", @"12", @"HEAD..@{u}"], nil, 20, &n);
        r[@"log"] = n ?: @"";
    }
    if ([r[@"behind"] intValue] > 0 && [r[@"ahead"] intValue] > 0)
        r[@"error"] = [NSString stringWithFormat:@"This checkout has %d commit(s) of its own that %@ does not have, so a fast-forward "
                       @"update is not possible. Merge or rebase with git yourself, then run mac/install.sh.", [r[@"ahead"] intValue], up];
    return r;
}

// ---------------------------------------------------------------------------------------------
// The install's steps: the "==> <name>" lines of mac/install.sh and mac/setup.sh, plus the app's own clone
// ---------------------------------------------------------------------------------------------
typedef struct { const char* name; const char* text; double weight; } Step;
static const Step kSteps[] = {
    {"source",   "Downloading Unhollowed",                                 2},
    {"unzip",    "Unpacking the disc image from the .zip",                 4},
    {"deps",     "Checking the build tools",                               1},
    {"venv",     "Setting up Python",                                      3},
    {"game",     "Copying the game from your disc image",                 6},
    {"firmware", "Getting the PS3 firmware files",                         4},
    {"decrypt",  "Decrypting the game's program",                          2},
    {"toolkit",  "Fetching the recompiler",                                4},
    {"lift",     "Translating the game's code (a few minutes)",           24},
    {"build",    "Compiling the game (the longest step)",                 50},
};
static const int kNSteps = sizeof kSteps / sizeof kSteps[0];
static int step_index(NSString* name) {
    for (int i = 0; i < kNSteps; i++) if ([name isEqualToString:@(kSteps[i].name)]) return i;
    return -1;
}

typedef enum { StNotInstalled, StInstalling, StFailed, StInstalled } State;

// ---------------------------------------------------------------------------------------------
// The icon: an original drawing (an ember with a sword in it), no game art
// ---------------------------------------------------------------------------------------------
static NSBitmapImageRep* draw_icon(int px) {
    NSBitmapImageRep* rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:px pixelsHigh:px bitsPerSample:8
        samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
    CGFloat s = px;
    NSRect box = NSInsetRect(NSMakeRect(0, 0, s, s), s * 0.1, s * 0.1);
    NSBezierPath* round = [NSBezierPath bezierPathWithRoundedRect:box xRadius:s * 0.18 yRadius:s * 0.18];
    [[[NSGradient alloc] initWithStartingColor:[NSColor colorWithSRGBRed:0.06 green:0.055 blue:0.05 alpha:1]
                                   endingColor:[NSColor colorWithSRGBRed:0.20 green:0.18 blue:0.16 alpha:1]] drawInBezierPath:round angle:90];
    [NSGraphicsContext saveGraphicsState];
    [round addClip];
    NSPoint c = NSMakePoint(s * 0.5, s * 0.33);
    NSGradient* glow = [[NSGradient alloc] initWithColorsAndLocations:
        [NSColor colorWithSRGBRed:1.0 green:0.80 blue:0.40 alpha:1.0], 0.0,
        [NSColor colorWithSRGBRed:0.98 green:0.45 blue:0.10 alpha:0.85], 0.25,
        [NSColor colorWithSRGBRed:0.70 green:0.15 blue:0.02 alpha:0.35], 0.6,
        [NSColor colorWithSRGBRed:0.30 green:0.05 blue:0.0 alpha:0.0], 1.0, nil];
    [glow drawFromCenter:c radius:0 toCenter:c radius:s * 0.36 options:0];
    // a mound of ash
    NSBezierPath* mound = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(s * 0.26, s * 0.17, s * 0.48, s * 0.13)];
    [[NSColor colorWithSRGBRed:0.10 green:0.08 blue:0.07 alpha:0.9] setFill];
    [mound fill];
    // the sword, point down in the ember
    NSColor* steel = [NSColor colorWithSRGBRed:0.86 green:0.84 blue:0.80 alpha:1];
    NSColor* dark = [NSColor colorWithSRGBRed:0.30 green:0.26 blue:0.22 alpha:1];
    NSBezierPath* blade = [NSBezierPath bezierPath];
    [blade moveToPoint:NSMakePoint(s * 0.5, s * 0.22)];
    [blade lineToPoint:NSMakePoint(s * 0.528, s * 0.27)];
    [blade lineToPoint:NSMakePoint(s * 0.528, s * 0.64)];
    [blade lineToPoint:NSMakePoint(s * 0.472, s * 0.64)];
    [blade lineToPoint:NSMakePoint(s * 0.472, s * 0.27)];
    [blade closePath];
    [[[NSGradient alloc] initWithStartingColor:steel endingColor:[NSColor colorWithSRGBRed:0.55 green:0.53 blue:0.50 alpha:1]] drawInBezierPath:blade angle:0];
    [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(s * 0.37, s * 0.635, s * 0.26, s * 0.035) xRadius:s * 0.012 yRadius:s * 0.012] fill];
    [dark setFill];
    [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(s * 0.37, s * 0.635, s * 0.26, s * 0.035) xRadius:s * 0.012 yRadius:s * 0.012] fill];
    [[NSBezierPath bezierPathWithRect:NSMakeRect(s * 0.485, s * 0.67, s * 0.03, s * 0.11)] fill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(s * 0.475, s * 0.77, s * 0.05, s * 0.05)] fill];
    // a few sparks
    [[NSColor colorWithSRGBRed:1 green:0.7 blue:0.3 alpha:0.9] setFill];
    CGFloat sp[][3] = {{0.40, 0.50, 0.012}, {0.61, 0.56, 0.009}, {0.56, 0.70, 0.007}, {0.36, 0.64, 0.006}};
    for (int i = 0; i < 4; i++)
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(s * sp[i][0], s * sp[i][1], s * sp[i][2] * 2, s * sp[i][2] * 2)] fill];
    [NSGraphicsContext restoreGraphicsState];
    [NSGraphicsContext restoreGraphicsState];
    return rep;
}
static NSImage* app_icon(void) {
    NSImage* im = [[NSImage alloc] initWithSize:NSMakeSize(512, 512)];
    [im addRepresentation:draw_icon(512)];
    [im addRepresentation:draw_icon(1024)];
    return im;
}
static int write_iconset(NSString* dir) {
    [fm() createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    for (int pt = 16; pt <= 512; pt *= 2)
        for (int scale = 1; scale <= 2; scale++) {
            NSString* name = scale == 1 ? [NSString stringWithFormat:@"icon_%dx%d.png", pt, pt]
                                        : [NSString stringWithFormat:@"icon_%dx%d@2x.png", pt, pt];
            NSData* png = [draw_icon(pt * scale) representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
            if (![png writeToFile:[dir stringByAppendingPathComponent:name] atomically:YES]) return 1;
        }
    return 0;
}

// ---------------------------------------------------------------------------------------------
// Views
// ---------------------------------------------------------------------------------------------
@interface Flipped : NSView
@end
@implementation Flipped
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)r { [NSColor.windowBackgroundColor setFill]; NSRectFill(r); }   // so --snapshot has the window's colour
@end

// The box a disc image (or a .dkey) is dropped on; a click opens the file chooser.
@interface DropZone : NSView
@property (copy) void (^dropped)(NSString* path);
@property (copy) void (^clicked)(void);
@property NSString* title;
@property NSString* detail;
@property BOOL hot, filled;
@end
@implementation DropZone
- (instancetype)initWithFrame:(NSRect)f {
    if ((self = [super initWithFrame:f])) [self registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
    return self;
}
- (BOOL)isFlipped { return YES; }
- (NSString*)pathIn:(id<NSDraggingInfo>)info {
    NSArray* urls = [info.draggingPasteboard readObjectsForClasses:@[NSURL.class] options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}];
    NSURL* u = urls.firstObject;
    NSString* ext = u.pathExtension.lowercaseString;
    BOOL dir = NO;
    if (u && [fm() fileExistsAtPath:u.path isDirectory:&dir] && dir && ![ext isEqual:@"app"]) return u.path;   // explained, not taken
    return [@[@"iso", @"zip", @"dkey", @"key"] containsObject:ext] ? u.path : nil;
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)info {
    if (![self pathIn:info]) return NSDragOperationNone;
    _hot = YES; self.needsDisplay = YES;
    return NSDragOperationCopy;
}
- (void)draggingExited:(id<NSDraggingInfo>)info { _hot = NO; self.needsDisplay = YES; }
- (BOOL)performDragOperation:(id<NSDraggingInfo>)info {
    _hot = NO; self.needsDisplay = YES;
    NSString* p = [self pathIn:info];
    if (p && _dropped) _dropped(p);
    return p != nil;
}
- (void)mouseUp:(NSEvent*)e { if (_clicked) _clicked(); }
- (void)resetCursorRects { [self addCursorRect:self.bounds cursor:NSCursor.pointingHandCursor]; }
- (void)drawRect:(NSRect)r {
    NSRect b = NSInsetRect(self.bounds, 1.5, 1.5);
    NSBezierPath* p = [NSBezierPath bezierPathWithRoundedRect:b xRadius:12 yRadius:12];
    NSColor* accent = NSColor.controlAccentColor;
    [(_hot ? [accent colorWithAlphaComponent:0.15] : [NSColor.labelColor colorWithAlphaComponent:_filled ? 0.06 : 0.03]) setFill];
    [p fill];
    if (!_filled) { CGFloat dash[] = {7, 5}; [p setLineDash:dash count:2 phase:0]; }
    p.lineWidth = _hot ? 2.5 : 1.5;
    [(_hot ? accent : [NSColor.secondaryLabelColor colorWithAlphaComponent:0.6]) setStroke];
    [p stroke];
    NSMutableParagraphStyle* ps = [NSMutableParagraphStyle new];
    ps.alignment = NSTextAlignmentCenter;
    ps.lineBreakMode = NSLineBreakByTruncatingMiddle;
    NSDictionary* ta = @{NSFontAttributeName: [NSFont systemFontOfSize:16 weight:NSFontWeightSemibold],
                         NSForegroundColorAttributeName: NSColor.labelColor, NSParagraphStyleAttributeName: ps};
    NSDictionary* da = @{NSFontAttributeName: [NSFont systemFontOfSize:12], NSForegroundColorAttributeName: NSColor.secondaryLabelColor,
                         NSParagraphStyleAttributeName: ps};
    CGFloat h = self.bounds.size.height, w = self.bounds.size.width;
    [_title drawInRect:NSMakeRect(16, h / 2 - 24, w - 32, 24) withAttributes:ta];
    [_detail drawInRect:NSMakeRect(16, h / 2 + 4, w - 32, 36) withAttributes:da];
}
@end

// The launcher's banner: the game's own art from the player's game/PS3_GAME (PIC1.PNG filling the box, darkened, with
// ICON0.PNG screen-blended over it, so its black background drops out); nothing from the game ships with the app.
@interface Banner : NSView
@property NSImage* back;
@property NSImage* icon;
@end
@implementation Banner
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)r {
    NSRect b = self.bounds;
    [NSGraphicsContext saveGraphicsState];
    [[NSBezierPath bezierPathWithRoundedRect:b xRadius:8 yRadius:8] addClip];
    [NSColor.blackColor setFill];
    NSRectFill(b);
    NSDictionary* hints = @{NSImageHintInterpolation: @(NSImageInterpolationHigh)};
    if (_back) {   // aspect fill
        NSSize s = _back.size;
        CGFloat k = MAX(b.size.width / s.width, b.size.height / s.height), w = s.width * k, h = s.height * k;
        [_back drawInRect:NSMakeRect((b.size.width - w) / 2, (b.size.height - h) / 2, w, h) fromRect:NSZeroRect
                operation:NSCompositingOperationSourceOver fraction:_icon ? 0.7 : 1 respectFlipped:YES hints:hints];
    }
    if (_icon) {   // aspect fit, with a margin
        NSSize s = _icon.size;
        CGFloat h = b.size.height - 20, w = h * s.width / s.height;
        if (w > b.size.width - 20) { w = b.size.width - 20; h = w * s.height / s.width; }
        [_icon drawInRect:NSMakeRect((b.size.width - w) / 2, (b.size.height - h) / 2, w, h) fromRect:NSZeroRect
                operation:_back ? NSCompositingOperationScreen : NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:hints];
    }
    [NSGraphicsContext restoreGraphicsState];
}
@end

// ---------------------------------------------------------------------------------------------
// The app
// ---------------------------------------------------------------------------------------------
@interface App : NSObject <NSApplicationDelegate, NSTextFieldDelegate, NSWindowDelegate>
@property NSWindow* window;
@property State state;
@property NSString* image;          // the disc image chosen (.iso or .zip)
@property NSString* keyHex;         // its disc key, 32 hex digits
@property NSString* keySource;      // the file it came from, or nil (typed)
@property NSString* notice;         // a line shown in the not-installed state (why the last install stopped)
@property NSString* imageStatus;    // what the image is: decrypted, encrypted, not-ps3, unknown (.zip); nil while it is read
@property BOOL keyRequired;         // setup.sh said the image needs a key (or that the key given is wrong)
// installing
@property NSTask* task;
@property NSMutableArray<NSString*>* plan;   // the steps this run will go through, in order
@property int stepIdx;                       // index into kSteps, -1 before the first
@property double subFraction;                // within the step (ninja's [n/m], the game files' size)
@property NSString* phaseText;               // when not in a step (waiting for the tools, Homebrew, ...)
@property NSString* lastError;
@property NSString* failedStep;
@property NSDate* started;
@property NSTimer* timer;
@property BOOL update, cancelled, showLog, waitingInstall;
@property NSString* waitKind;                // "clt" or "brew" while waiting for Apple's or Homebrew's installer
@property NSDate* waitStarted;
@property BOOL waitTimedOut;                 // waited long enough to suggest Retry
@property NSFileHandle* logFile;
@property id activity;
// widgets that change without a rebuild
@property NSProgressIndicator* bar;
@property NSTextField* stepLabel, *timeLabel, *keyField, *keyStatus, *playStatus;
@property NSButton* installButton, *playButton;
@property NSScrollView* logScroll;
@property NSTextView* logView;
@property NSTask* game;
// the launcher (installed)
@property NSPopUpButton* fpsPop, *sizePop, *resPop, *inputPop;
@property NSTextField* fpsHint, *resHint, *nameField, *extraField, *launcherStatus, *keysStatus;
@property NSButton* moviesCheck, *logCheck, *updateButton;
@property BOOL pullFirst, checking, rechecked;   // rechecked: the pre-pull update check passed
@property NSPanel* keysPanel;
@property int listen;          // the Controls slot waiting for a key, -1 = none
@property id keyMonitor;
@end

static void save_settings_for_image(App* a) {
    if (a.image) g_set[@"image"] = a.image;
    if (a.keyHex) g_set[@"key"] = a.keyHex; else [g_set removeObjectForKey:@"key"];
    save_settings();
}

@implementation App

// ---- small builders (the content view is flipped: y grows down) ----
- (NSTextField*)label:(NSString*)s at:(NSRect)f size:(CGFloat)size weight:(NSFontWeight)w color:(NSColor*)c in:(NSView*)v {
    NSTextField* t = [NSTextField wrappingLabelWithString:s ?: @""];
    t.frame = f;
    t.font = [NSFont systemFontOfSize:size weight:w];
    t.textColor = c ?: NSColor.labelColor;
    t.selectable = NO;
    [v addSubview:t];
    return t;
}
- (NSButton*)button:(NSString*)title at:(NSRect)f action:(SEL)a in:(NSView*)v {
    NSButton* b = [NSButton buttonWithTitle:title target:self action:a];
    b.frame = f;
    [v addSubview:b];
    return b;
}
- (NSButton*)check:(NSString*)title on:(BOOL)on at:(NSRect)f action:(SEL)a in:(NSView*)v {
    NSButton* b = [NSButton checkboxWithTitle:title target:self action:a];
    b.frame = f;
    b.state = on ? NSControlStateValueOn : NSControlStateValueOff;
    [v addSubview:b];
    return b;
}
- (void)logScrollNeeded {
    if (_logScroll) return;
    _logScroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, 560, 220)];
    _logScroll.hasVerticalScroller = YES;
    _logScroll.borderType = NSBezelBorder;
    _logView = [[NSTextView alloc] initWithFrame:_logScroll.bounds];
    _logView.editable = NO;
    _logView.richText = NO;
    _logView.font = [NSFont monospacedSystemFontOfSize:10.5 weight:NSFontWeightRegular];
    _logView.textContainerInset = NSMakeSize(4, 4);
    _logView.autoresizingMask = NSViewWidthSizable;
    _logView.textContainer.widthTracksTextView = YES;
    _logScroll.documentView = _logView;
}

// ---- the window, built again for each state ----
static const CGFloat W = 600, M = 20;
- (void)rebuild {
    NSView* v = [[Flipped alloc] initWithFrame:NSMakeRect(0, 0, W, 400)];
    CGFloat y = M;
    // the launcher shows the game's own banner instead of the app's header (when the game files have one)
    NSImage* pic = nil, *icon = nil;
    if (_state == StInstalled) {
        pic = [[NSImage alloc] initWithContentsOfFile:at(@"game/PS3_GAME/PIC1.PNG")];
        icon = [[NSImage alloc] initWithContentsOfFile:at(@"game/PS3_GAME/ICON0.PNG")];
    }
    if (pic || icon) {
        Banner* b = [[Banner alloc] initWithFrame:NSMakeRect(M, y, W - 2 * M, 176)];
        b.back = pic; b.icon = icon;
        [v addSubview:b];
        y += 176 + 16;
    } else {
        NSImageView* iv = [NSImageView imageViewWithImage:NSApp.applicationIconImage ?: app_icon()];
        iv.frame = NSMakeRect(M - 6, y - 6, 64, 64);
        [v addSubview:iv];
        [self label:@"Unhollowed" at:NSMakeRect(M + 66, y, 400, 30) size:24 weight:NSFontWeightBold color:nil in:v];
        [self label:@"Dark Souls (PS3, BLUS-30782), running natively on your Mac" at:NSMakeRect(M + 67, y + 31, 460, 18) size:12
             weight:NSFontWeightRegular color:NSColor.secondaryLabelColor in:v];
        y += 70;
    }
    _bar = nil; _stepLabel = nil; _timeLabel = nil; _keyField = nil; _keyStatus = nil; _installButton = nil; _playButton = nil; _playStatus = nil;
    _fpsPop = _sizePop = _resPop = _inputPop = nil; _fpsHint = _resHint = _nameField = _extraField = _launcherStatus = nil;
    _moviesCheck = _logCheck = _updateButton = nil;
    switch (_state) {
    case StNotInstalled: y = [self buildSetup:v y:y]; break;
    case StInstalling:   y = [self buildInstalling:v y:y]; break;
    case StFailed:       y = [self buildFailed:v y:y]; break;
    case StInstalled:    y = [self buildInstalled:v y:y]; break;
    }
    y += M;
    v.frame = NSMakeRect(0, 0, W, y);
    NSRect old = _window.frame;
    NSRect nf = [_window frameRectForContentRect:NSMakeRect(0, 0, W, y)];
    nf.origin = NSMakePoint(old.origin.x, NSMaxY(old) - nf.size.height);
    _window.contentView = v;
    [_window setFrame:nf display:YES animate:NO];
    [self refreshProgress];
}

- (CGFloat)buildSetup:(NSView*)v y:(CGFloat)y {
    BOOL extracted = game_extracted();
    pid_t other = install_running_elsewhere();
    NSString* intro = partly_installed()
        ? @"An earlier install stopped partway. Click Install and it continues where it stopped."
        : @"You need your own copy of the game: a disc image of Dark Souls (USA, BLUS-30782), such as the Redump .iso "
          @"(or the .zip it comes in), with its disc key (.dkey) if the image is encrypted.";
    if (_notice) intro = _notice;
    if (g_translocated) {
        NSTextField* t = [self label:@"macOS opened Unhollowed from a temporary read-only copy (App Translocation), so it cannot see "
                                     @"the folder it came in. In Finder, drag Unhollowed.app into the Unhollowed folder it came with "
                                     @"(or into Applications), then open it again. Once the app has been moved, macOS runs it from "
                                     @"where it is."
                                  at:NSMakeRect(M, y, W - 2 * M, 60) size:13 weight:NSFontWeightSemibold color:NSColor.systemOrangeColor in:v];
        CGFloat th = ceil([t.cell cellSizeForBounds:NSMakeRect(0, 0, W - 2 * M, 1000)].height);
        t.frame = NSMakeRect(M, y, W - 2 * M, th);
        y += th + 10;
        _notice = nil; intro = nil;
    }
    if (intro) {
        NSTextField* t = [self label:intro at:NSMakeRect(M, y, W - 2 * M, 34) size:13 weight:NSFontWeightRegular
                               color:_notice ? NSColor.systemOrangeColor : nil in:v];
        CGFloat th = MAX(34, ceil([t.cell cellSizeForBounds:NSMakeRect(0, 0, W - 2 * M, 1000)].height));
        t.frame = NSMakeRect(M, y, W - 2 * M, th);
        y += th + 8;
    }

    DropZone* dz = [[DropZone alloc] initWithFrame:NSMakeRect(M, y, W - 2 * M, 96)];
    __weak App* me = self;
    dz.dropped = ^(NSString* p) { [me takeFile:p]; };
    dz.clicked = ^{ [me chooseImage:nil]; };
    if (_image) {
        dz.filled = YES;
        dz.title = _image.lastPathComponent;
        NSString* what = !_imageStatus ? @"Reading the image..."
            : [_imageStatus isEqual:@"decrypted"] ? @"Decrypted image: no disc key needed"
            : [_imageStatus isEqual:@"encrypted"] ? @"Encrypted image: needs its disc key"
            : [_imageStatus isEqual:@"not-ps3"] ? @"This is not a PS3 game disc image"
            : nil;
        dz.detail = [NSString stringWithFormat:@"%.1f GB  -  %@%@%@\nClick or drop another file to change it", file_size(_image) / kGB,
                     short_path(_image.stringByDeletingLastPathComponent), what ? @"  -  " : @"", what ?: @""];
    } else if (extracted) {
        dz.filled = YES;
        dz.title = @"The game files are already copied from your disc";
        dz.detail = @"No disc image needed to finish the install";
    } else {
        dz.title = @"Drop your Dark Souls disc image here";
        dz.detail = @"or click to choose it  (.iso, or the .zip it came in)";
    }
    [v addSubview:dz];
    y += 106;

    // the disc key (not for an image known to be decrypted)
    if ((!extracted || _image) && ![_imageStatus isEqual:@"decrypted"] && ![_imageStatus isEqual:@"not-ps3"]) {
        [self label:@"Disc key" at:NSMakeRect(M, y + 3, 80, 18) size:13 weight:NSFontWeightSemibold color:nil in:v];
        _keyField = [NSTextField textFieldWithString:_keyHex ?: @""];
        _keyField.frame = NSMakeRect(M + 80, y, 300, 24);
        _keyField.placeholderString = @"32 hex digits, or choose the .dkey file";
        _keyField.font = [NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightRegular];
        _keyField.delegate = self;
        [v addSubview:_keyField];
        [self button:@"Choose .dkey..." at:NSMakeRect(M + 390, y - 2, 150, 28) action:@selector(chooseKey:) in:v];
        y += 28;
        _keyStatus = [self label:@"" at:NSMakeRect(M + 80, y, W - 2 * M - 80, 32) size:11 weight:NSFontWeightRegular
                           color:NSColor.secondaryLabelColor in:v];
        [self updateKeyStatus];
        y += 38;
    }

    // what the build needs
    NSBox* sep = [[NSBox alloc] initWithFrame:NSMakeRect(M, y, W - 2 * M, 1)];
    sep.boxType = NSBoxSeparator;
    [v addSubview:sep];
    y += 10;
    [self label:@"What the install needs" at:NSMakeRect(M, y, 300, 18) size:13 weight:NSFontWeightSemibold color:nil in:v];
    y += 24;
    BOOL clt = clt_installed(), brew = brew_prefix() != nil;
    NSArray* miss = brew ? missing_packages() : nil;
    double free = free_bytes(), need = needed_bytes(_image);
    y = [self prereqRow:v y:y ok:clt title:@"Apple Command Line Tools"
                 detail:clt ? @"Installed." : @"Apple's free compilers. Install opens Apple's installer; it takes a few minutes."
                 button:clt ? nil : @"Install..." action:@selector(installCLT:)];
    y = [self prereqRow:v y:y ok:brew title:@"Homebrew"
                 detail:brew ? [NSString stringWithFormat:@"Installed (%@).", brew_prefix()]
                             : @"Installs the open-source build tools. Opens Terminal, which asks for your Mac password once."
                 button:brew ? nil : @"Install..." action:@selector(installBrew:)];
    BOOL pk = brew && miss.count == 0;
    y = [self prereqRow:v y:y ok:pk title:@"Build tools"
                 detail:pk ? @"cmake, ninja, SDL2, glslang, SPIRV-Cross, FFmpeg, Python 3, git: all there."
                    : brew ? [NSString stringWithFormat:@"Missing: %@ (installed with Homebrew).", [miss componentsJoinedByString:@", "]]
                           : @"cmake, ninja, SDL2, glslang, SPIRV-Cross, FFmpeg, Python 3 (after Homebrew)."
                 button:(brew && !pk) ? @"Install" : nil action:@selector(installPackages:)];
    BOOL space = free >= need;
    y = [self prereqRow:v y:y ok:space title:@"Free disk space"
                 detail:[NSString stringWithFormat:@"%.0f GB free on this disk, about %.0f GB needed.%@", free / kGB, need / kGB,
                                                   space ? @"" : @" Free some space first."]
                 button:nil action:nil];
    y += 6;
    NSString* where = g_translocated ? @"Move the app first (see the top of this window)."
        : have_sources()
        ? [NSString stringWithFormat:@"Installs into %@", short_path(g_root)]
        : [NSString stringWithFormat:@"Downloads Unhollowed's tools from GitHub into %@ and installs there.", short_path(g_root)];
    [self label:where at:NSMakeRect(M, y, W - 2 * M, 30) size:11 weight:NSFontWeightRegular color:NSColor.secondaryLabelColor in:v];
    y += 34;
    if (other) {
        [self label:[NSString stringWithFormat:@"An install is already running in this folder (process %d).", other]
                 at:NSMakeRect(M, y, W - 2 * M, 18) size:12 weight:NSFontWeightRegular color:NSColor.systemOrangeColor in:v];
        y += 24;
    }
    _installButton = [self button:partly_installed() ? @"Continue Install" : @"Install" at:NSMakeRect(W - M - 200, y, 200, 40)
                           action:@selector(install:) in:v];
    _installButton.bezelStyle = NSBezelStyleRegularSquare;
    _installButton.font = [NSFont systemFontOfSize:16 weight:NSFontWeightSemibold];
    _installButton.keyEquivalent = @"\r";
    _installButton.bezelColor = NSColor.controlAccentColor;
    if (exists(log_path()))
        [self button:@"Show log" at:NSMakeRect(M, y + 6, 110, 28) action:@selector(showInstallLog:) in:v];
    [self updateInstallEnabled];
    return y + 40;
}
- (CGFloat)prereqRow:(NSView*)v y:(CGFloat)y ok:(BOOL)ok title:(NSString*)t detail:(NSString*)d button:(NSString*)b action:(SEL)a {
    NSTextField* mark = [self label:ok ? @"✓" : @"✕" at:NSMakeRect(M, y, 20, 20) size:15 weight:NSFontWeightBold
                              color:ok ? NSColor.systemGreenColor : NSColor.systemRedColor in:v];
    mark.alignment = NSTextAlignmentCenter;
    [self label:t at:NSMakeRect(M + 26, y + 1, 220, 18) size:13 weight:NSFontWeightMedium color:nil in:v];
    CGFloat dw = W - 2 * M - 26 - (b ? 110 : 0);
    [self label:d at:NSMakeRect(M + 26, y + 19, dw, 30) size:11 weight:NSFontWeightRegular color:NSColor.secondaryLabelColor in:v];
    if (b) [self button:b at:NSMakeRect(W - M - 100, y + 6, 100, 28) action:a in:v];
    return y + 50;
}

- (CGFloat)buildInstalling:(NSView*)v y:(CGFloat)y {
    _stepLabel = [self label:@"" at:NSMakeRect(M, y, W - 2 * M, 20) size:15 weight:NSFontWeightSemibold color:nil in:v];
    y += 26;
    _bar = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(M, y, W - 2 * M, 20)];
    _bar.style = NSProgressIndicatorStyleBar;
    _bar.minValue = 0; _bar.maxValue = 1;
    [v addSubview:_bar];
    y += 26;
    _timeLabel = [self label:@"" at:NSMakeRect(M, y, W - 2 * M, 32) size:11 weight:NSFontWeightRegular color:NSColor.secondaryLabelColor in:v];
    y += 38;
    if (_waitTimedOut && _waitKind) {
        NSTextField* h = [self label:[self waitHint] at:NSMakeRect(M, y, W - 2 * M, 34) size:12 weight:NSFontWeightRegular
                               color:NSColor.systemOrangeColor in:v];
        CGFloat th = ceil([h.cell cellSizeForBounds:NSMakeRect(0, 0, W - 2 * M, 1000)].height);
        h.frame = NSMakeRect(M, y, W - 2 * M, th);
        y += th + 10;
    }
    [self button:_showLog ? @"Hide details" : @"Show details" at:NSMakeRect(M, y, 130, 28) action:@selector(toggleLog:) in:v];
    [self button:@"Stop" at:NSMakeRect(W - M - 100, y, 100, 28) action:@selector(stopInstall:) in:v];
    if (_waitTimedOut && _waitKind) [self button:@"Retry" at:NSMakeRect(W - M - 206, y, 100, 28) action:@selector(retryWait:) in:v];
    y += 36;
    if (_showLog) y = [self placeLog:v y:y];
    return y;
}
- (CGFloat)placeLog:(NSView*)v y:(CGFloat)y {
    [self logScrollNeeded];
    _logScroll.frame = NSMakeRect(M, y, W - 2 * M, 240);
    [v addSubview:_logScroll];
    [_logView scrollToEndOfDocument:nil];
    return y + 248;
}

- (NSString*)friendlyError {
    NSString* s = _failedStep;
    NSString* what = _lastError.length ? _lastError : @"The install stopped with an error.";
    what = [[what substringToIndex:1].uppercaseString stringByAppendingString:[what substringFromIndex:1]];
    if (![what hasSuffix:@"."] && ![what hasSuffix:@")"]) what = [what stringByAppendingString:@"."];
    if ([what containsString:@"leaves it alone"] || [what containsString:@"not an Unhollowed checkout"]) return what;   // says what to do
    NSString* hint;
    if ([s isEqual:@"game"] || [s isEqual:@"unzip"])
        hint = @"Check that the image is Dark Souls (USA), BLUS-30782, that it copied completely, and that the disc key is the one for it.";
    else if ([s isEqual:@"decrypt"])
        hint = @"Only the USA disc, version 1.00, is supported. If a download failed, check your internet connection.";
    else if ([s isEqual:@"source"] || [s isEqual:@"venv"] || [s isEqual:@"toolkit"] || [s isEqual:@"firmware"])
        hint = @"This step downloads files: check your internet connection.";
    else if ([s isEqual:@"lift"] || [s isEqual:@"build"])
        hint = @"This is probably a bug in the port: click Copy log and paste it into a bug report.";
    else hint = @"";
    return [NSString stringWithFormat:@"%@\n%@%@Click Try again and the install continues where it stopped.", what, hint, hint.length ? @" " : @""];
}
- (CGFloat)buildFailed:(NSView*)v y:(CGFloat)y {
    int si = _failedStep ? step_index(_failedStep) : -1;
    NSString* head = si >= 0 ? [NSString stringWithFormat:@"The install stopped at: %s", kSteps[si].text] : @"The install stopped";
    [self label:head at:NSMakeRect(M, y, W - 2 * M, 20) size:15 weight:NSFontWeightSemibold color:NSColor.systemRedColor in:v];
    y += 26;
    NSTextField* t = [self label:[self friendlyError] at:NSMakeRect(M, y, W - 2 * M, 80) size:12 weight:NSFontWeightRegular color:nil in:v];
    t.selectable = YES;
    CGFloat th = ceil([t.cell cellSizeForBounds:NSMakeRect(0, 0, W - 2 * M, 1000)].height);
    t.frame = NSMakeRect(M, y, W - 2 * M, th);
    y += th + 14;
    [self button:@"Copy log" at:NSMakeRect(M, y, 100, 28) action:@selector(copyLog:) in:v];
    [self button:@"Show log" at:NSMakeRect(M + 106, y, 100, 28) action:@selector(showInstallLog:) in:v];
    [self button:@"Back" at:NSMakeRect(M + 212, y, 80, 28) action:@selector(back:) in:v];
    NSButton* again = [self button:@"Try again" at:NSMakeRect(W - M - 140, y - 4, 140, 36) action:@selector(install:) in:v];
    again.bezelStyle = NSBezelStyleRegularSquare;
    again.font = [NSFont systemFontOfSize:14 weight:NSFontWeightSemibold];
    again.keyEquivalent = @"\r";
    again.bezelColor = NSColor.controlAccentColor;
    y += 40;
    return [self placeLog:v y:y];
}

- (NSPopUpButton*)popup:(NSArray<NSString*>*)items at:(NSRect)f tip:(NSString*)tip in:(NSView*)v {
    NSPopUpButton* p = [[NSPopUpButton alloc] initWithFrame:f pullsDown:NO];
    [p addItemsWithTitles:items];
    p.target = self;
    p.action = @selector(optChanged:);
    p.toolTip = tip;
    [v addSubview:p];
    return p;
}
- (NSTextField*)rowLabel:(NSString*)s y:(CGFloat)y in:(NSView*)v {
    return [self label:s at:NSMakeRect(M, y + 4, 110, 18) size:13 weight:NSFontWeightRegular color:nil in:v];
}
// The launcher: the play options of mac/play.sh, PLAY, and the tools around it.
- (CGFloat)buildInstalled:(NSView*)v y:(CGFloat)y {
    const CGFloat X = M + 116, PW = 300, FW = W - M - X;
    [self rowLabel:@"Frame rate" y:y in:v];
    _fpsPop = [self popup:@[@"60 fps", @"30 fps (the original game)"] at:NSMakeRect(X - 3, y, PW, 26)
                      tip:@"60 fps is the frame-rate unlock (DSR_60FPS=1); 30 fps is the game's own cap (DSR_60FPS=0), lighter on the CPU." in:v];
    y += 30;
    _fpsHint = [self label:@"" at:NSMakeRect(X, y, FW, 32) size:11 weight:NSFontWeightRegular color:NSColor.secondaryLabelColor in:v];
    y += 36;

    [self rowLabel:@"Window" y:y in:v];
    NSMutableArray* sizes = [NSMutableArray arrayWithArray:@[@"1280 x 720 (the original)", @"1600 x 900", @"1920 x 1080", @"2560 x 1440",
                                                             @"Fullscreen"]];
    NSString* cur = g_set[@"size"];
    if (![kSizes containsObject:cur]) [sizes addObject:[cur stringByReplacingOccurrencesOfString:@"x" withString:@" x "]];   // set by hand
    _sizePop = [self popup:sizes at:NSMakeRect(X - 3, y, PW, 26)
                       tip:@"The size of the game's window (DSR_SIZE), or the whole screen (PS3_WINDOW_MODE=fullscreen). "
                           @"Cmd+F in the game switches fullscreen on and off." in:v];
    y += 32;

    [self rowLabel:@"Resolution" y:y in:v];
    _resPop = [self popup:@[@"1x  1280 x 720 (the original)", @"1.5x  1920 x 1080", @"2x  2560 x 1440", @"3x  3840 x 2160"]
                       at:NSMakeRect(X - 3, y, PW, 26)
                      tip:@"The resolution the game is drawn at, before the picture is scaled to the window (DSR_RES_SCALE). "
                          @"Higher is sharper and shimmers less, and costs GPU time." in:v];
    y += 30;
    _resHint = [self label:@"" at:NSMakeRect(X, y, FW, 18) size:11 weight:NSFontWeightRegular color:NSColor.secondaryLabelColor in:v];
    y += 26;

    _moviesCheck = [self check:@"Play movies" on:[g_set[@"movies"] boolValue] at:NSMakeRect(X, y, 200, 20) action:@selector(optChanged:) in:v];
    _moviesCheck.toolTip = @"The intro and cut-scene movies, through FFmpeg (brew install ffmpeg). Off: they are skipped (DSR_MOVIES=0).";
    _logCheck = [self check:@"Detailed log (slower)" on:[g_set[@"log"] boolValue] at:NSMakeRect(X + 200, y, FW - 200, 20)
                     action:@selector(optChanged:) in:v];
    _logCheck.toolTip = @"The runtime's detailed lines in logs/last_run_err.txt (PS3_VERBOSE=1). Only when asked in a bug report: it costs frames.";
    y += 34;

    [self rowLabel:@"Input" y:y in:v];
    _inputPop = [self popup:@[@"Controller, keyboard and mouse", @"Controller only", @"Keyboard and mouse only"] at:NSMakeRect(X - 3, y, PW, 26)
                        tip:@"What the game listens to (PS3_INPUT_MODE). A DualSense, DualShock 4 or Xbox controller works when connected." in:v];
    y += 36;

    [self rowLabel:@"Name" y:y in:v];
    _nameField = [NSTextField textFieldWithString:g_set[@"name"]];
    _nameField.frame = NSMakeRect(X, y + 1, 180, 24);
    _nameField.placeholderString = @"Chosen";
    _nameField.delegate = self;
    _nameField.toolTip = @"There is no on-screen keyboard yet: a new character gets this name (DSR_NAME). Letters, digits and spaces, up to 16.";
    [v addSubview:_nameField];
    [self label:@"the name a new character gets" at:NSMakeRect(X + 190, y + 6, FW - 190, 18) size:11 weight:NSFontWeightRegular
          color:NSColor.secondaryLabelColor in:v];
    y += 34;

    [self rowLabel:@"Extra settings" y:y in:v];
    _extraField = [NSTextField textFieldWithString:g_set[@"extra"]];
    _extraField.frame = NSMakeRect(X, y + 1, FW, 24);
    _extraField.placeholderString = @"NAME=value NAME=value";
    _extraField.delegate = self;
    _extraField.toolTip = @"For testing, or when asked in a bug report: NAME=value pairs separated by spaces, passed to mac/play.sh. "
                          @"They are set last, so they win over the choices above.";
    [v addSubview:_extraField];
    y += 40;

    _playButton = [self button:@"PLAY" at:NSMakeRect(M, y, W - 2 * M, 54) action:@selector(play:) in:v];
    _playButton.bezelStyle = NSBezelStyleRegularSquare;
    _playButton.font = [NSFont systemFontOfSize:22 weight:NSFontWeightBold];
    _playButton.keyEquivalent = @"\r";
    _playButton.bezelColor = NSColor.controlAccentColor;
    y += 62;
    const CGFloat gap = 6, bw = (W - 2 * M - 3 * gap) / 4;
    _updateButton = [self button:@"Check for updates" at:NSMakeRect(M, y, bw, 28) action:@selector(checkForUpdates:) in:v];
    _updateButton.toolTip = @"Asks GitHub for a newer version. A git checkout without changes of its own is updated here (git pull, "
                            @"then mac/install.sh rebuilds what changed).";
    [self button:@"Report a problem" at:NSMakeRect(M + (bw + gap), y, bw, 28) action:@selector(reportProblem:) in:v].toolTip =
        @"Packs the logs of the last two runs and the install, crash reports and this Mac's specs into a zip (no saves or game "
        @"files; your user name, the Mac's name and your home folder taken out) and shows it in Finder.";
    [self button:@"Controls..." at:NSMakeRect(M + 2 * (bw + gap), y, bw, 28) action:@selector(showControls:) in:v].toolTip =
        @"Change the keyboard and mouse keys.";
    [self button:@"Folders ▾" at:NSMakeRect(M + 3 * (bw + gap), y, bw, 28) action:@selector(foldersMenu:) in:v].toolTip =
        @"The game folder, your saves and the logs.";
    y += 36;
    _launcherStatus = [self label:@"" at:NSMakeRect(M, y + 4, W - 2 * M - 120, 18) size:11 weight:NSFontWeightRegular
                            color:NSColor.secondaryLabelColor in:v];
    _launcherStatus.maximumNumberOfLines = 1;
    _launcherStatus.lineBreakMode = NSLineBreakByTruncatingTail;
    NSButton* re = [self button:@"Reinstall / Update..." at:NSMakeRect(W - M - 150, y, 150, 24) action:@selector(reinstall:) in:v];
    re.font = [NSFont systemFontOfSize:11];
    re.controlSize = NSControlSizeSmall;
    re.toolTip = @"Runs the install again in this folder and rebuilds what changed. Your saves and the copied game files are kept.";
    y += 26;
    [self writeOptions];
    [self updatePlayStatus];
    return y;
}
- (void)writeOptions {
    [_fpsPop selectItemAtIndex:[g_set[@"fps60"] boolValue] ? 0 : 1];
    NSString* cur = g_set[@"size"];
    NSUInteger si = [kSizes indexOfObject:cur];
    [_sizePop selectItemAtIndex:si != NSNotFound ? (NSInteger)si : _sizePop.numberOfItems - 1];
    NSUInteger ri = [kResScales indexOfObject:g_set[@"res"]];
    [_resPop selectItemAtIndex:ri == NSNotFound ? 0 : (NSInteger)ri];
    NSUInteger ii = [kInputModes indexOfObject:g_set[@"input"]];
    [_inputPop selectItemAtIndex:ii == NSNotFound ? 0 : (NSInteger)ii];
    [self updateHints];
}
- (void)readOptions {
    if (!_fpsPop) return;
    g_set[@"fps60"] = @(_fpsPop.indexOfSelectedItem == 0);
    NSInteger si = _sizePop.indexOfSelectedItem;
    if (si >= 0 && si < (NSInteger)kSizes.count) g_set[@"size"] = kSizes[si];   // else: the size set by hand stays
    g_set[@"res"] = kResScales[MAX(0, MIN((NSInteger)kResScales.count - 1, _resPop.indexOfSelectedItem))];
    g_set[@"input"] = kInputModes[MAX(0, MIN((NSInteger)kInputModes.count - 1, _inputPop.indexOfSelectedItem))];
    g_set[@"movies"] = @(_moviesCheck.state == NSControlStateValueOn);
    g_set[@"log"] = @(_logCheck.state == NSControlStateValueOn);
    g_set[@"name"] = _nameField.stringValue ?: @"";
    g_set[@"extra"] = _extraField.stringValue ?: @"";
}
- (IBAction)optChanged:(id)s { [self readOptions]; save_settings(); [self updateHints]; [self updatePlayStatus]; }
- (void)updateHints {
    long hz = NSScreen.mainScreen.maximumFramesPerSecond;
    if (_fpsPop.indexOfSelectedItem == 1)
        _fpsHint.stringValue = @"The game's own frame rate: lighter on the Mac (2 Edge workers instead of 6).";
    else
        _fpsHint.stringValue = [NSString stringWithFormat:@"Twice the original: the frame-rate unlock. It keeps about 8 cores busy; an M2 Pro "
                                @"holds 60 through the Undead Asylum.%@", hz && hz % 60 ? [NSString stringWithFormat:@" May look uneven on your %ld Hz screen.", hz] : @""];
    static NSString* const px[] = {@"1280 x 720", @"1920 x 1080", @"2560 x 1440", @"3840 x 2160"};
    NSInteger r = MAX(0, MIN(3, _resPop.indexOfSelectedItem));
    _resHint.stringValue = r == 0 ? @"The game's own resolution: the lightest on the GPU."
                                  : [NSString stringWithFormat:@"Drawn at %@, then scaled to the window. Costs GPU time.", px[r]];
}
- (void)updatePlayStatus {
    _playButton.enabled = _game == nil;
    _playButton.title = _game ? @"Playing..." : @"PLAY";
    _updateButton.enabled = _game == nil && !_checking;
    if (_playStatus) _playStatus.stringValue = _game ? @"Dark Souls is running in its own window." : @"";
    if (!_launcherStatus) return;
    NSString* s;
    if (_game) s = @"Playing. Dark Souls is running in its own window.";
    else if (_checking) s = @"Asking GitHub for a newer version...";
    else {
        NSMutableArray* parts = [NSMutableArray arrayWithObject:sysctl_string("machdep.cpu.brand_string")];
        [parts addObject:installed() ? @"ready to play" : @"not ready: the build or the game files are missing (Reinstall)"];
        if (port_version().length) [parts addObject:port_version()];
        if ([g_set[@"movies"] boolValue] && !have_ffmpeg()) [parts addObject:@"no FFmpeg: movies are skipped"];
        s = [parts componentsJoinedByString:@"  ·  "];
    }
    _launcherStatus.stringValue = s;
}

// ---- choosing the image and the key ----
- (void)takeFile:(NSString*)p {
    NSString* ext = p.pathExtension.lowercaseString;
    if ([ext isEqual:@"dkey"] || [ext isEqual:@"key"]) { [self takeKeyFile:p]; return; }
    BOOL dir = NO;
    if ([fm() fileExistsAtPath:p isDirectory:&dir] && dir) {
        NSAlert* a = [NSAlert new];
        a.messageText = @"Choose the disc image, not a folder.";
        a.informativeText = exists([p stringByAppendingPathComponent:@"PS3_GAME"])
            ? @"Installing from a dumped game folder (PS3_GAME) is not supported yet. Use the disc image (.iso) of your disc, "
              @"or the .zip it came in."
            : @"Unhollowed installs from a disc image of Dark Souls (USA, BLUS-30782): an .iso, or the .zip it came in.";
        if (_window.visible) [a beginSheetModalForWindow:_window completionHandler:nil];
        else [a runModal];
        return;
    }
    _image = p;
    _notice = nil;
    _keyRequired = NO;
    NSString* k = key_file_next_to(p);
    if (k) { _keyHex = hex_key_from_file(k); _keySource = k; }
    else if (_keySource) { _keyHex = nil; _keySource = nil; }   // the old image's key does not go with this one
    [self checkImage];
    [self rebuild];
}
// Reads whether the image is encrypted, in the background (at once for the --snapshot and --install tests).
- (void)checkImage {
    NSString* img = _image;
    _imageStatus = nil;
    if (!img) return;
    NSArray* args = NSProcessInfo.processInfo.arguments;
    if ([args containsObject:@"--snapshot"] || [args containsObject:@"--install"]) { _imageStatus = disc_status(img); return; }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString* st = disc_status(img);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (![self.image isEqual:img]) return;
            self.imageStatus = st;
            if (self.state == StNotInstalled) [self rebuild];
        });
    });
}
- (void)takeKeyFile:(NSString*)p {
    NSString* h = hex_key_from_file(p);
    if (!h) {
        NSAlert* a = [NSAlert new];
        a.messageText = @"That is not a disc key file.";
        a.informativeText = @"A disc key (.dkey) is 16 bytes, or a text file with 32 hex digits.";
        [a beginSheetModalForWindow:_window completionHandler:nil];
        return;
    }
    _keyHex = h; _keySource = p;
    _keyField.stringValue = h;
    [self updateKeyStatus];
    [self updateInstallEnabled];
}
- (void)chooseImage:(id)s {
    NSOpenPanel* p = [NSOpenPanel openPanel];
    p.message = @"Choose your Dark Souls disc image (.iso, or the .zip it came in)";
    p.allowedFileTypes = @[@"iso", @"zip", @"dkey", @"key"];
    if (_image) p.directoryURL = [NSURL fileURLWithPath:_image.stringByDeletingLastPathComponent];
    [p beginSheetModalForWindow:_window completionHandler:^(NSModalResponse r) {
        if (r == NSModalResponseOK) [self takeFile:p.URL.path];
    }];
}
- (void)chooseKey:(id)s {
    NSOpenPanel* p = [NSOpenPanel openPanel];
    p.message = @"Choose the disc key file (.dkey) for your disc image";
    p.allowedFileTypes = @[@"dkey", @"key", @"txt"];
    if (_image) p.directoryURL = [NSURL fileURLWithPath:_image.stringByDeletingLastPathComponent];
    [p beginSheetModalForWindow:_window completionHandler:^(NSModalResponse r) {
        if (r == NSModalResponseOK) [self takeKeyFile:p.URL.path];
    }];
}
- (void)controlTextDidChange:(NSNotification*)n {
    if (n.object == _nameField || n.object == _extraField) { [self readOptions]; save_settings(); return; }
    if (n.object != _keyField) return;
    _keyHex = hex_key_from_text(_keyField.stringValue);
    _keySource = nil;
    [self updateKeyStatus];
    [self updateInstallEnabled];
}
- (void)updateKeyStatus {
    if (!_keyStatus) return;
    NSString* typed = [_keyField.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (_keyHex && _keySource) {
        _keyStatus.stringValue = [NSString stringWithFormat:@"✓ From %@", _keySource.lastPathComponent];
        _keyStatus.textColor = NSColor.systemGreenColor;
    } else if (_keyHex) {
        _keyStatus.stringValue = @"✓ Looks right.";
        _keyStatus.textColor = NSColor.systemGreenColor;
    } else if (typed.length) {
        _keyStatus.stringValue = @"A disc key is exactly 32 hex digits (0-9, A-F).";
        _keyStatus.textColor = NSColor.systemOrangeColor;
    } else if (_image && ![self keyNeeded]) {
        _keyStatus.stringValue = @"Not needed for a decrypted image. If yours is encrypted (Redump images are), the install "
                                 @"asks for it: the .dkey file, or the \"Disc Key\" on redump.org.";
        _keyStatus.textColor = NSColor.secondaryLabelColor;
    } else {
        _keyStatus.stringValue = @"Redump disc images are encrypted; the disc key unlocks yours. It is the .dkey file (or the \"Disc Key\" "
                                 @"on the disc's redump.org page). A .dkey next to the image is found by itself.";
        _keyStatus.textColor = _keyRequired ? NSColor.systemOrangeColor : NSColor.secondaryLabelColor;
    }
}
// A key is needed for an image known to be encrypted, or when the last run said so; a .zip (unknown) goes without one
// and setup.sh's "need the disc key" brings the user back here (-keyProblem:).
- (BOOL)keyNeeded { return _keyRequired || [_imageStatus isEqual:@"encrypted"]; }
- (BOOL)readyToInstall {
    if (g_translocated) return NO;
    if (game_extracted() && !_image) return YES;
    if (!_image || !exists(_image) || !_imageStatus || [_imageStatus isEqual:@"not-ps3"]) return NO;
    return _keyHex || ![self keyNeeded];
}
- (void)updateInstallEnabled { _installButton.enabled = [self readyToInstall] && !install_running_elsewhere(); }

// ---- the install ----
- (void)log:(NSString*)line {
    if (_logFile) [_logFile writeData:[[line stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding]];
    [self logScrollNeeded];
    NSTextStorage* ts = _logView.textStorage;
    BOOL atEnd = NSMaxY(_logView.visibleRect) >= NSMaxY(_logView.bounds) - 20;
    [ts appendAttributedString:[[NSAttributedString alloc] initWithString:[line stringByAppendingString:@"\n"]
        attributes:@{NSFontAttributeName: _logView.font, NSForegroundColorAttributeName: NSColor.textColor}]];
    if (ts.length > 1500000) [ts deleteCharactersInRange:NSMakeRange(0, ts.length - 1000000)];
    if (atEnd) [_logView scrollToEndOfDocument:nil];
    [self parse:line];
}
- (void)parse:(NSString*)line {
    if ([line hasPrefix:@"==> "]) {
        NSString* rest = [line substringFromIndex:4];
        NSString* name = [rest componentsSeparatedByString:@" "].firstObject;
        int i = step_index(name);
        if (i >= 0) {
            _stepIdx = i; _subFraction = 0; _phaseText = nil;
            if (![_plan containsObject:name]) [_plan addObject:name];
        } else if ([name isEqual:@"done"]) {
            _subFraction = 1;
        }
        [self refreshProgress];
    } else if ([line hasPrefix:@"ERROR: "]) {
        _lastError = [line substringFromIndex:7];
    } else if (_stepIdx >= 0 && !strcmp(kSteps[_stepIdx].name, "build") && [line hasPrefix:@"["]) {
        NSScanner* sc = [NSScanner scannerWithString:line];
        int n = 0, m = 0;
        sc.scanLocation = 1;
        if ([sc scanInt:&n] && [sc scanString:@"/" intoString:NULL] && [sc scanInt:&m] && m > 0) {
            _subFraction = (double)n / m;
            [self refreshProgress];
        }
    }
}
- (double)overallFraction {
    if (_stepIdx < 0) return 0;
    double total = 0, before = 0;
    NSString* cur = @(kSteps[_stepIdx].name);
    BOOL seen = NO;
    for (NSString* s in _plan) {
        double w = kSteps[step_index(s)].weight;
        total += w;
        if ([s isEqual:cur]) seen = YES;
        else if (!seen) before += w;
    }
    if (total <= 0) return 0;
    return MIN(1.0, (before + kSteps[_stepIdx].weight * MIN(_subFraction, 1.0)) / total);
}
- (void)refreshProgress {
    if (_state == StInstalling && _stepLabel) {
        if (_stepIdx >= 0) {
            NSUInteger n = [_plan indexOfObject:@(kSteps[_stepIdx].name)];
            _stepLabel.stringValue = [NSString stringWithFormat:@"Step %lu of %lu: %s", (unsigned long)(n == NSNotFound ? 0 : n + 1),
                                      (unsigned long)_plan.count, kSteps[_stepIdx].text];
            _bar.indeterminate = NO;
            _bar.doubleValue = [self overallFraction];
            static int traced = -1;   // UNHOLLOWED_TRACE=1: the progress on stdout, every 5%
            if (env("UNHOLLOWED_TRACE") && (int)(_bar.doubleValue * 20) != traced) {
                traced = (int)(_bar.doubleValue * 20);
                printf("progress %3.0f%%  %s\n", _bar.doubleValue * 100, _stepLabel.stringValue.UTF8String);
                fflush(stdout);
            }
        } else {
            _stepLabel.stringValue = _phaseText ?: @"Getting ready...";
            _bar.indeterminate = YES;
            [_bar startAnimation:nil];
        }
        int secs = _started ? (int)-[_started timeIntervalSinceNow] : 0;
        if (_waitKind) {
            int w = _waitStarted ? (int)-[_waitStarted timeIntervalSinceNow] : 0;
            _timeLabel.stringValue = [NSString stringWithFormat:@"Waiting %d:%02d. This window continues by itself once it is installed.",
                                      w / 60, w % 60];
            return;
        }
        _timeLabel.stringValue = [NSString stringWithFormat:@"%d:%02d elapsed. A first install takes about 20 to 40 minutes; "
                                  @"you can use your Mac meanwhile. Stop it any time: it continues where it stopped.", secs / 60, secs % 60];
    }
}
- (void)tick:(NSTimer*)t {
    [self refreshProgress];
    // the game step: how much of the image is copied so far (about 90% of the image's size ends up in game/)
    if (_stepIdx >= 0 && !strcmp(kSteps[_stepIdx].name, "game") && _task) {
        double expect = 4.7 * 1e9;
        NSString* iso = [_image.pathExtension.lowercaseString isEqual:@"iso"] ? _image : nil;
        if (iso) expect = file_size(iso) * 0.9;
        NSString* game = at(@"game");
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            NSTask* du = [NSTask new];
            du.executableURL = [NSURL fileURLWithPath:@"/usr/bin/du"];
            du.arguments = @[@"-sk", game];
            NSPipe* p = [NSPipe pipe];
            du.standardOutput = p; du.standardError = NSFileHandle.fileHandleWithNullDevice;
            if (![du launchAndReturnError:nil]) return;
            NSData* d = [p.fileHandleForReading readDataToEndOfFile];
            [du waitUntilExit];
            double kb = [[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] doubleValue];
            dispatch_async(dispatch_get_main_queue(), ^{
                if (self.stepIdx >= 0 && !strcmp(kSteps[self.stepIdx].name, "game")) {
                    self.subFraction = MIN(0.98, kb * 1024 / expect);
                    [self refreshProgress];
                }
            });
        });
    }
}

// Runs a program, its output (stdout + stderr) line by line into the log; done(exit code) on the main thread.
- (void)run:(NSString*)exe args:(NSArray*)args cwd:(NSString*)cwd env:(NSDictionary*)extra done:(void (^)(int))done {
    NSTask* t = [NSTask new];
    t.executableURL = [NSURL fileURLWithPath:exe];
    t.arguments = args;
    if (cwd) t.currentDirectoryURL = [NSURL fileURLWithPath:cwd];
    NSMutableDictionary* e = [NSProcessInfo.processInfo.environment mutableCopy];
    e[@"PATH"] = tool_path();
    e[@"HOMEBREW_NO_ENV_HINTS"] = @"1";
    e[@"NONINTERACTIVE"] = @"1";
    e[@"PYTHONUNBUFFERED"] = @"1";
    [e addEntriesFromDictionary:extra ?: @{}];
    t.environment = e;
    NSPipe* pipe = [NSPipe pipe];
    t.standardOutput = pipe;
    t.standardError = pipe;
    t.standardInput = NSFileHandle.fileHandleWithNullDevice;
    NSError* err = nil;
    [self log:[NSString stringWithFormat:@"$ %@ %@", exe.lastPathComponent, [args componentsJoinedByString:@" "]]];
    if (![t launchAndReturnError:&err]) {
        [self log:[NSString stringWithFormat:@"could not start %@: %@", exe, err.localizedDescription]];
        done(127);
        return;
    }
    _task = t;
    int fd = pipe.fileHandleForReading.fileDescriptor;
    NSFileHandle* keep = pipe.fileHandleForReading;
    [NSThread detachNewThreadWithBlock:^{
        NSMutableData* buf = [NSMutableData data];
        char chunk[16384];
        for (;;) {
            ssize_t n = read(fd, chunk, sizeof chunk);
            if (n <= 0) break;
            [buf appendBytes:chunk length:n];
            NSMutableArray* lines = [NSMutableArray array];
            const char* b = buf.bytes;
            NSUInteger start = 0, len = buf.length;
            for (NSUInteger i = 0; i < len; i++)
                if (b[i] == '\n' || b[i] == '\r') {
                    if (i > start) {
                        NSString* s = [[NSString alloc] initWithBytes:b + start length:i - start encoding:NSUTF8StringEncoding]
                                   ?: [[NSString alloc] initWithBytes:b + start length:i - start encoding:NSISOLatin1StringEncoding];
                        [lines addObject:s];
                    }
                    start = i + 1;
                }
            [buf replaceBytesInRange:NSMakeRange(0, start) withBytes:NULL length:0];
            if (lines.count) dispatch_async(dispatch_get_main_queue(), ^{ for (NSString* l in lines) [self log:l]; });
        }
        if (buf.length) {
            NSString* s = [[NSString alloc] initWithData:buf encoding:NSUTF8StringEncoding] ?: @"";
            dispatch_async(dispatch_get_main_queue(), ^{ [self log:s]; });
        }
        [t waitUntilExit];
        (void)keep;
        int code = t.terminationReason == NSTaskTerminationReasonExit ? t.terminationStatus : 128 + t.terminationStatus;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.task == t) self.task = nil;
            done(code);
        });
    }];
}

- (void)beginRun {
    _plan = [NSMutableArray array];
    _stepIdx = -1; _subFraction = 0; _phaseText = nil; _lastError = nil; _failedStep = nil; _cancelled = NO;
    _started = NSDate.date;
    [self logScrollNeeded];
    _logView.string = @"";
    NSString* lp = log_path();
    [fm() createDirectoryAtPath:lp.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    NSString* prev = [lp.stringByDeletingPathExtension stringByAppendingString:@"_prev.log"];
    [fm() removeItemAtPath:prev error:nil];
    [fm() moveItemAtPath:lp toPath:prev error:nil];
    [fm() createFileAtPath:lp contents:nil attributes:nil];
    _logFile = [NSFileHandle fileHandleForWritingAtPath:lp];
    _activity = [NSProcessInfo.processInfo beginActivityWithOptions:NSActivityUserInitiated | NSActivityIdleSystemSleepDisabled
                                                             reason:@"Installing Dark Souls"];
    _timer = [NSTimer scheduledTimerWithTimeInterval:2 target:self selector:@selector(tick:) userInfo:nil repeats:YES];
    _state = StInstalling;
    [self rebuild];
    [self log:[NSString stringWithFormat:@"Unhollowed install, %@, into %@", NSDate.date, g_root]];
}
- (void)endRun {
    if ([NSProcessInfo.processInfo.arguments containsObject:@"--exit-after"])
        dispatch_async(dispatch_get_main_queue(), ^{   // after the window shows the outcome
            NSArray* a = NSProcessInfo.processInfo.arguments;
            NSUInteger i = [a indexOfObject:@"--snapshot-end"];
            if (i != NSNotFound && i + 1 < a.count) [self snapshot:a[i + 1]];
            printf("unhollowed: run ended: %s\n", self.state == StInstalled ? "installed" : self.state == StFailed ? "failed" : "stopped");
            exit(self.state == StInstalled ? 0 : 1);
        });
    [_timer invalidate]; _timer = nil;
    if (_activity) { [NSProcessInfo.processInfo endActivity:_activity]; _activity = nil; }
    [_logFile closeFile]; _logFile = nil;
    _waitingInstall = NO;
}
- (void)fail:(NSString*)why step:(NSString*)step {
    if (why) _lastError = why;
    _failedStep = step ?: (_stepIdx >= 0 ? @(kSteps[_stepIdx].name) : nil);
    if (_lastError) [self log:[@"ERROR: " stringByAppendingString:_lastError]];
    [self endRun];
    _state = StFailed;
    [self rebuild];
    [NSApp requestUserAttention:NSCriticalRequest];
}
- (void)stopped {
    _waitKind = nil; _waitTimedOut = NO;
    [self endRun];
    if (installed()) { _state = StInstalled; [self rebuild]; return; }   // an update stopped: the game still plays
    _notice = @"The install was stopped. Click Continue Install and it picks up where it stopped.";
    _state = StNotInstalled;
    [self rebuild];
}

- (IBAction)install:(id)s {
    if (_state == StInstalling) return;
    if (![self readyToInstall] && _state != StFailed) return;
    _notice = nil;
    save_settings_for_image(self);
    [self beginRun];
    [self advance];
}
// One thing at a time: whatever is missing first is done, then this runs again.
- (void)advance {
    if (_cancelled) { [self stopped]; return; }
    if (!clt_installed()) { [self waitForCLT]; return; }
    if (!brew_prefix()) { [self waitForBrew]; return; }
    NSArray* miss = missing_packages();
    if (miss.count) { [self brewInstall:miss then:^{ [self advance]; }]; return; }
    double need = needed_bytes(_image), free = free_bytes();
    if (free < need) {
        [self fail:[NSString stringWithFormat:@"Not enough free disk space: %.0f GB free, about %.0f GB needed. Free some space, then try again.",
                    free / kGB, need / kGB] step:@"deps"];
        return;
    }
    if (!have_sources()) { [self cloneThen:^{ [self advance]; }]; return; }
    if (((_update && g_managed) || _pullFirst) && exists(at(@".git"))) {
        _update = NO; _pullFirst = NO;
        [self gitPullThen:^{ [self advance]; }];
        return;
    }
    _update = NO; _pullFirst = NO;
    [self runInstallScript];
}

- (void)waitForCLT {
    if (!_waitingInstall) {
        _waitKind = @"clt"; _waitStarted = NSDate.date; _waitTimedOut = NO;
        _waitingInstall = YES;
        NSAlert* a = [NSAlert new];
        a.messageText = @"Apple's Command Line Tools are needed";
        a.informativeText = @"They are Apple's free compilers. Click Install, then click Install in the window Apple opens and agree to "
                            @"Apple's license. It takes a few minutes; this window continues by itself when they are there.";
        [a addButtonWithTitle:@"Install"];
        [a addButtonWithTitle:@"Cancel"];
        if ([a runModal] != NSAlertFirstButtonReturn) { [self stopped]; return; }
        [self openCLTInstaller];
    }
    _phaseText = [self waitText];
    [self refreshProgress];
    [self pollUntil:^BOOL { return clt_installed(); }];
}
- (void)openCLTInstaller {
    [self log:@"$ xcode-select --install"];
    [NSTask launchedTaskWithExecutableURL:[NSURL fileURLWithPath:@"/usr/bin/xcode-select"] arguments:@[@"--install"] error:nil
                       terminationHandler:nil];
}
static const double kWaitHint = 20 * 60;   // after this long without the tools or Homebrew, the window suggests Retry
- (NSString*)waitText {
    BOOL clt = [_waitKind isEqual:@"clt"];
    if (!_waitTimedOut)
        return clt ? @"Waiting for Apple's Command Line Tools to finish installing..."
                   : @"Waiting for Homebrew to finish installing in Terminal...";
    return clt ? @"Still waiting for Apple's Command Line Tools"
               : @"Still waiting for Homebrew";
}
- (NSString*)waitHint {
    return [_waitKind isEqual:@"clt"]
        ? @"Did Apple's installer window open? If you closed it or it showed an error, click Retry to open it again, "
          @"or Stop. (Software Update in System Settings can also install the Command Line Tools.)"
        : @"Did the Terminal window open, and did Homebrew finish there? Homebrew needs an administrator account and your "
          @"password. Click Retry to open it again, or Stop.";
}
- (IBAction)retryWait:(id)s {
    if ([_waitKind isEqual:@"clt"]) [self openCLTInstaller]; else [self openHomebrewInstaller];
    _waitStarted = NSDate.date; _waitTimedOut = NO;
    _phaseText = [self waitText];
    [self rebuild];
}
- (void)waitForBrew {
    if (!_waitingInstall) {
        _waitKind = @"brew"; _waitStarted = NSDate.date; _waitTimedOut = NO;
        _waitingInstall = YES;
        NSAlert* a = [NSAlert new];
        a.messageText = @"Homebrew is needed";
        a.informativeText = @"Homebrew installs the open-source tools the build uses. Click Open Terminal: a Terminal window runs "
                            @"Homebrew's official installer. It asks for your Mac password (nothing shows while you type; press "
                            @"Return) and to press Return once more. This window continues by itself when Homebrew is there.";
        [a addButtonWithTitle:@"Open Terminal"];
        [a addButtonWithTitle:@"Cancel"];
        if ([a runModal] != NSAlertFirstButtonReturn) { [self stopped]; return; }
        [self openHomebrewInstaller];
    }
    _phaseText = [self waitText];
    [self refreshProgress];
    [self pollUntil:^BOOL { return brew_prefix() != nil; }];
}
- (void)openHomebrewInstaller {
    NSString* f = [support_dir() stringByAppendingPathComponent:@"Install Homebrew.command"];
    [fm() createDirectoryAtPath:support_dir() withIntermediateDirectories:YES attributes:nil error:nil];
    NSString* script = [NSString stringWithFormat:
        @"#!/bin/bash\n"
        @"# Written by Unhollowed.app: Homebrew's official installer (https://brew.sh)\n"
        @"echo 'Installing Homebrew for Unhollowed. When it asks for your password, type your Mac password'\n"
        @"echo '(nothing shows while you type) and press Return.'\necho\n"
        @"%@\n"
        @"echo\necho 'Done. You can close this window; Unhollowed continues by itself.'\n", kHomebrewInstall];
    [script writeToFile:f atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [fm() setAttributes:@{NSFilePosixPermissions: @0755} ofItemAtPath:f error:nil];
    [self log:[@"Opened Terminal: " stringByAppendingString:kHomebrewInstall]];
    NSURL* term = [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:@"com.apple.Terminal"];
    NSWorkspaceOpenConfiguration* c = [NSWorkspaceOpenConfiguration configuration];
    [NSWorkspace.sharedWorkspace openURLs:@[[NSURL fileURLWithPath:f]] withApplicationAtURL:term configuration:c completionHandler:nil];
}
- (void)pollUntil:(BOOL (^)(void))cond {
    [NSTimer scheduledTimerWithTimeInterval:4 repeats:YES block:^(NSTimer* t) {
        if (self.cancelled) { [t invalidate]; [self stopped]; return; }
        if (cond()) {
            [t invalidate];
            self.waitingInstall = NO; self.phaseText = nil; self.waitKind = nil; self.waitTimedOut = NO;
            if (self.state == StInstalling) [self rebuild];
            [self advance];
            return;
        }
        if (!self.waitTimedOut && -[self.waitStarted timeIntervalSinceNow] > kWaitHint) {
            self.waitTimedOut = YES;
            self.phaseText = [self waitText];
            [self rebuild];
        }
    }];
}
- (void)installCLT:(id)s { [NSTask launchedTaskWithExecutableURL:[NSURL fileURLWithPath:@"/usr/bin/xcode-select"] arguments:@[@"--install"] error:nil terminationHandler:nil]; }
- (void)installBrew:(id)s { [self openHomebrewInstaller]; }
- (void)installPackages:(id)s {
    [self beginRun];
    [self brewInstall:missing_packages() then:^{ [self endRun]; self.state = StNotInstalled; [self rebuild]; }];
}
- (void)brewInstall:(NSArray*)pkgs then:(void (^)(void))next {
    _phaseText = [NSString stringWithFormat:@"Installing with Homebrew: %@", [pkgs componentsJoinedByString:@" "]];
    [self refreshProgress];
    NSString* brew = [brew_prefix() stringByAppendingPathComponent:@"bin/brew"];
    [self run:brew args:[@[@"install"] arrayByAddingObjectsFromArray:pkgs] cwd:NSHomeDirectory() env:nil done:^(int code) {
        if (self.cancelled) { [self stopped]; return; }
        if (code != 0 || missing_packages().count) {
            [self fail:self.lastError ?: [NSString stringWithFormat:@"brew install %@ did not finish (exit code %d).",
                                          [pkgs componentsJoinedByString:@" "], code] step:@"deps"];
            return;
        }
        next();
    }];
}
- (void)cloneThen:(void (^)(void))next {
    NSString* repo = env("UNHOLLOWED_REPO") ?: kDefaultRepo, *branch = env("UNHOLLOWED_BRANCH") ?: @"main";
    _plan = [NSMutableArray arrayWithObject:@"source"];
    [self parse:@"==> source"];
    NSString* missing = [missing_markers(g_root) componentsJoinedByString:@", "];
    if (!g_managed) {   // UNHOLLOWED_ROOT names a folder that is not a checkout: never cloned over or deleted
        [self fail:[NSString stringWithFormat:@"%@ is not an Unhollowed checkout (missing: %@).", short_path(g_root), missing] step:@"source"];
        return;
    }
    if (exists(g_root)) {
        // Only the app's own clone that never got as far as the install (none of the game's or the user's files in it) is
        // replaced; a folder with the copied game, saves or the built port is left alone.
        NSArray* kept = user_data_in(g_root);
        if (kept.count) {
            [self fail:[NSString stringWithFormat:@"Some of Unhollowed's own files are missing from %@ (%@), and it also holds your "
                        @"files (%@/), so the app leaves it alone. Move hdd0/ (your saves) somewhere safe, then delete that folder "
                        @"and click Try again; or put the missing files back (in Terminal, in that folder: git checkout -- .)",
                        short_path(g_root), missing, [kept componentsJoinedByString:@"/, "]] step:@"source"];
            return;
        }
        NSString* aside = [g_root stringByAppendingFormat:@".old-%d", (int)NSDate.date.timeIntervalSince1970];
        NSError* err = nil;
        if (![fm() moveItemAtPath:g_root toPath:aside error:&err]) {   // a rename: instant; the delete runs in the background
            [self fail:[NSString stringWithFormat:@"Could not move the unfinished download %@ aside (%@).", short_path(g_root),
                        err.localizedDescription] step:@"source"];
            return;
        }
        [self log:[NSString stringWithFormat:@"removing the unfinished download (%@)", short_path(aside)]];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ [fm() removeItemAtPath:aside error:nil]; });
    }
    [fm() createDirectoryAtPath:g_root.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    [self run:which(@"git") ?: @"/usr/bin/git" args:@[@"clone", @"--depth", @"1", @"--branch", branch, repo, g_root]
          cwd:g_root.stringByDeletingLastPathComponent env:nil done:^(int code) {
        if (self.cancelled) { [self stopped]; return; }
        if (code != 0 || !have_sources()) {
            [self fail:code ? [NSString stringWithFormat:@"Could not download %@ (git clone exit code %d).", repo, code]
                            : [NSString stringWithFormat:@"The download (%@, branch %@) has no mac/setup.sh: this version of "
                                                         @"Unhollowed has no Mac install yet.", repo, branch] step:@"source"];
            return;
        }
        next();
    }];
}
- (void)gitPullThen:(void (^)(void))next {
    // checked again right before pulling (off the main thread: the toolkit check takes a while): the answer to the
    // question may have come much later
    if (!self.rechecked) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSDictionary* again = update_check(NO);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (again[@"error"]) { [self fail:again[@"error"] step:@"source"]; return; }
                self.rechecked = YES;
                [self gitPullThen:next];
            });
        });
        return;
    }
    self.rechecked = NO;
    _plan = [NSMutableArray arrayWithObject:@"source"];
    [self parse:@"==> source"];
    [self run:which(@"git") ?: @"/usr/bin/git" args:@[@"-C", g_root, @"pull", @"--ff-only"] cwd:g_root env:nil done:^(int code) {
        if (self.cancelled) { [self stopped]; return; }
        if (code != 0) { [self fail:@"Could not update the sources (git pull)." step:@"source"]; return; }
        next();
    }];
}
- (void)runInstallScript {
    NSMutableDictionary* e = [NSMutableDictionary dictionary];
    if (_image) e[@"DSR_ISO"] = _image;
    if (_keyHex && ![_imageStatus isEqual:@"decrypted"]) e[@"DSR_KEY"] = _keyHex;
    BOOL zip = [_image.pathExtension.lowercaseString isEqual:@"zip"] && !game_extracted();
    NSString* script = at(@"mac/install.sh");
    if (!exists(script)) script = at(@"mac/setup.sh");
    // the steps this run goes through (the ones already done pass quickly)
    for (NSString* s in @[@"deps", @"venv", @"game", @"firmware", @"decrypt", @"toolkit", @"lift", @"build"]) {   // setup.sh's ALL
        if ([s isEqual:@"deps"] && zip && ![_plan containsObject:@"unzip"]) [_plan addObject:@"unzip"];
        if (![_plan containsObject:s]) [_plan addObject:s];
    }
    NSMutableArray* sargs = [NSMutableArray arrayWithObject:script];
    for (NSString* st in [env("UNHOLLOWED_STEPS") componentsSeparatedByString:@" "]) if (st.length) [sargs addObject:st];   // tests
    [self run:@"/bin/zsh" args:sargs cwd:g_root env:e done:^(int code) {
        if (self.cancelled) { [self stopped]; return; }
        if (code != 0 && [self inputProblem]) return;
        if (code != 0) { [self fail:nil step:nil]; return; }
        if (!installed()) { [self fail:@"The install finished, but the game is not there (port/build_mac)." step:@"build"]; return; }
        [self log:@"Installed."];
        [self endRun];
        self.state = StInstalled;
        [self rebuild];
        [NSApp requestUserAttention:NSInformationalRequest];
    }];
}
// setup.sh stopped for something only the user can give (its ERROR texts): back to the first screen, asking for it.
- (BOOL)inputProblem {
    NSString* e = _lastError ?: @"";
    NSString* why = nil;
    if ([e containsString:@"need the disc key"]) {
        why = @"Your disc image is encrypted, so it needs its disc key: paste the 32 hex digits or choose the .dkey file, "
              @"then click %@.";
        _keyHex = nil; _keySource = nil;
    } else if ([e containsString:@"disc key does not decrypt"]) {
        why = @"That disc key does not unlock this image. Choose the .dkey made for this exact disc (or paste its \"Disc Key\" "
              @"from redump.org), then click %@.";
        _keyHex = nil; _keySource = nil;
    } else if ([e containsString:@"choose your disc image again"]) {
        why = @"The install needs your disc image once more (for the PS3 firmware files on it). Choose it, then click %@.";
        _image = nil; _imageStatus = nil;
    }
    if (!why) return NO;
    why = [NSString stringWithFormat:why, partly_installed() ? @"Continue Install" : @"Install"];
    if (!_image) [g_set removeObjectForKey:@"image"];
    _keyRequired = _image != nil;
    [self log:@"(the install needs something from you; see the window)"];
    [self endRun];
    _notice = why;
    _state = StNotInstalled;
    [self rebuild];
    [NSApp requestUserAttention:NSCriticalRequest];
    return YES;
}
- (void)killTask {
    if (!_task.running) return;
    pid_t pid = _task.processIdentifier, pg = getpgid(pid);
    if (pg > 0 && pg != getpgrp()) killpg(pg, SIGTERM); else kill(pid, SIGTERM);   // NSTask gives the child its own group
}
- (IBAction)stopInstall:(id)s {
    _cancelled = YES;
    if (_task.running) [self killTask];   // its completion calls -stopped
    else if (!_waitingInstall) [self stopped];
}
- (IBAction)toggleLog:(id)s { _showLog = !_showLog; [self rebuild]; }
- (IBAction)back:(id)s { _state = installed() ? StInstalled : StNotInstalled; [self rebuild]; }
- (IBAction)copyLog:(id)s {
    NSString* t = [NSString stringWithContentsOfFile:log_path() encoding:NSUTF8StringEncoding error:nil] ?: _logView.string;
    t = [t stringByReplacingOccurrencesOfString:NSHomeDirectory() withString:@"~"];
    [NSPasteboard.generalPasteboard clearContents];
    [NSPasteboard.generalPasteboard setString:t forType:NSPasteboardTypeString];
}
- (IBAction)showInstallLog:(id)s {
    if (exists(log_path())) [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:log_path()]];
}

// ---- playing ----
- (void)message:(NSString*)text info:(NSString*)info {
    NSAlert* a = [NSAlert new];
    a.messageText = text;
    a.informativeText = info ?: @"";
    [a runModal];
}
// Checks before a start; NO = a message was shown.
- (BOOL)canPlay {
    if (!installed()) {
        [self message:@"Dark Souls is not fully installed here." info:@"The build (port/build_mac) or the game files (game/) are missing. "
                                                                    @"Click Reinstall / Update to run the install again."];
        return NO;
    }
    NSString* why = name_problem(g_set[@"name"]);
    if (why) { [self message:why info:@"Change it in the Name box."]; return NO; }
    NSString* bad = nil;
    if (!parse_extra(g_set[@"extra"], [NSMutableArray array], &bad)) {
        [self message:@"Extra settings are NAME=value pairs separated by spaces; this one is not:" info:bad];
        return NO;
    }
    return YES;
}
- (IBAction)play:(id)s {
    if (_game) return;
    [_window makeFirstResponder:nil];
    [self readOptions];
    save_settings();
    if (![self canPlay]) return;
    NSTask* t = [NSTask new];
    t.executableURL = [NSURL fileURLWithPath:@"/bin/sh"];
    t.arguments = @[at(@"mac/play.sh")];
    t.currentDirectoryURL = [NSURL fileURLWithPath:g_root];
    t.environment = play_env(YES);
    t.standardInput = NSFileHandle.fileHandleWithNullDevice;
    NSString* out = at(@"logs/launcher_play.txt");
    [fm() createDirectoryAtPath:at(@"logs") withIntermediateDirectories:YES attributes:nil error:nil];
    [fm() createFileAtPath:out contents:nil attributes:nil];
    t.standardOutput = [NSFileHandle fileHandleForWritingAtPath:out];
    t.standardError = t.standardOutput;
    t.terminationHandler = ^(NSTask* done) {
        int code = done.terminationReason == NSTaskTerminationReasonExit ? done.terminationStatus : 128 + done.terminationStatus;
        dispatch_async(dispatch_get_main_queue(), ^{ [self gameDone:code]; });
    };
    NSError* err = nil;
    if (![t launchAndReturnError:&err]) {
        NSAlert* a = [NSAlert alertWithError:err];
        [a runModal];
        return;
    }
    _game = t;
    [self updatePlayStatus];
}
- (void)gameDone:(int)code {
    _game = nil;
    [self updatePlayStatus];
    [_window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    if (code == 0 || code == 143 || code == 130) return;
    NSAlert* a = [NSAlert new];
    a.alertStyle = NSAlertStyleWarning;
    a.messageText = [NSString stringWithFormat:@"Dark Souls stopped with an error (code %d).", code];
    a.informativeText = @"The game's log is logs/last_run_err.txt in the game folder. Make a report? It packs the logs and this Mac's "
                        @"model into a zip you can attach to a bug report.";
    [a addButtonWithTitle:@"Make a report"];
    [a addButtonWithTitle:@"Show log"];
    [a addButtonWithTitle:@"Not now"];
    NSModalResponse r = [a runModal];
    if (r == NSAlertFirstButtonReturn) [self reportProblem:nil];
    else if (r == NSAlertSecondButtonReturn) [self showGameLog:nil];
}
- (IBAction)openFolder:(id)s { [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:g_root]]; }
- (IBAction)showGameLog:(id)s {
    NSString* l = [game_log_dir() stringByAppendingPathComponent:@"last_run_err.txt"];
    if (exists(l)) [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:l]];
    else if (exists(log_path())) [self showInstallLog:nil];
}

// ---- Report a problem ----
- (IBAction)reportProblem:(id)s {
    NSString* why = nil, *zip = make_report(&why);
    if (!zip) { [self message:@"Report a problem" info:why]; return; }
    [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:zip]]];
    [self message:@"The report is ready."
             info:[NSString stringWithFormat:@"%@ is shown in Finder (in the logs folder). It holds the game's and the install's logs "
                   @"and this Mac's specs, no saves or game files; your user name and home folder are taken out. Attach it to your "
                   @"GitHub issue.", zip.lastPathComponent]];
}

// ---- Folders ----
- (IBAction)foldersMenu:(NSButton*)sender {
    NSMenu* m = [NSMenu new];
    NSArray* items = @[@[@"Game folder", g_root],
                       @[@"Saves (gamedata/.../savedata)", saves_dir()],
                       @[@"Game data and its cache (hdd0)", env("PS3_HDD0_ROOT") ?: at(@"hdd0")],
                       @[@"Logs", game_log_dir()],
                       @[@"-", @""],
                       @[@"Game log of the last run", [game_log_dir() stringByAppendingPathComponent:@"last_run_err.txt"]],
                       @[@"Install log", log_path()]];
    for (NSArray* it in items) {
        if ([it[0] isEqual:@"-"]) { [m addItem:NSMenuItem.separatorItem]; continue; }
        NSMenuItem* mi = [m addItemWithTitle:it[0] action:@selector(openPath:) keyEquivalent:@""];
        mi.target = self;
        mi.representedObject = it[1];
        mi.toolTip = short_path(it[1]);
    }
    [m popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, sender.bounds.size.height + 4) inView:sender];
}
- (void)openPath:(NSMenuItem*)item {
    NSString* p = item.representedObject;
    if (!exists(p)) { [self message:@"There is nothing there yet:" info:short_path(p)]; return; }
    [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:p]];
}

// ---- Check for updates ----
- (IBAction)checkForUpdates:(id)s {
    if (_checking || _game) return;
    _checking = YES;
    [self updatePlayStatus];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSDictionary* r = update_check(YES);
        dispatch_async(dispatch_get_main_queue(), ^{
            self.checking = NO;
            [self updatePlayStatus];
            [self updateChecked:r];
        });
    });
}
- (void)updateChecked:(NSDictionary*)r {
    int behind = [r[@"behind"] intValue];
    NSAlert* a = [NSAlert new];
    if (r[@"error"]) {
        a.messageText = behind > 0 ? [NSString stringWithFormat:@"%d newer change%s on GitHub", behind, behind == 1 ? "" : "s"]
                                   : @"Check for updates";
        a.informativeText = r[@"error"];
        [a runModal];
        return;
    }
    if (behind <= 0) {
        [self message:@"You have the newest version." info:[NSString stringWithFormat:@"This checkout is up to date with %@.", r[@"upstream"]]];
        return;
    }
    a.messageText = [NSString stringWithFormat:@"%d newer change%s on GitHub (%@)", behind, behind == 1 ? "" : "s", r[@"upstream"]];
    a.informativeText = [NSString stringWithFormat:@"%@%@\nUpdate now? The app gets them (git pull --ff-only) and runs mac/install.sh, "
                         @"which rebuilds what changed (a few minutes, or longer when the game's code changed). Your saves are kept.",
                         r[@"log"] ?: @"", behind > 12 ? @"\n..." : @""];
    [a addButtonWithTitle:@"Update"];
    [a addButtonWithTitle:@"Not now"];
    if ([a runModal] != NSAlertFirstButtonReturn) return;
    _pullFirst = YES;
    [self beginRun];
    [self advance];
}

// ---- the Controls window ----
enum { K_SLOT = 1000 };   // a slot button's tag: K_SLOT + action * 2 + 0/1
- (NSButton*)slotButton:(int)slot { return [_keysPanel.contentView viewWithTag:K_SLOT + slot]; }
- (void)keysRefresh {
    for (int a = 0; a < N_ACTIONS; a++)
        for (int k = 0; k < 2; k++) {
            int slot = a * 2 + k;
            [self slotButton:slot].title = slot == _listen ? @"press a key..." : key_label(g_keys[a][k]);
        }
}
- (void)keysSay:(NSString*)t { _keysStatus.stringValue = t; }
- (void)bind:(NSString*)name {
    int a = _listen / 2, k = _listen % 2;
    _listen = -1;
    NSMutableArray<NSString*>* moved = [NSMutableArray array];
    for (int b = 0; b < N_ACTIONS; b++)
        for (int j = 0; j < 2; j++)
            if ([g_keys[b][j] isEqualToString:name] && !(b == a && j == k)) {
                g_keys[b][j] = @"";
                if (!g_keys[b][0].length) { g_keys[b][0] = g_keys[b][1]; g_keys[b][1] = @""; }
                if (b != a) [moved addObject:@(ACTIONS[b].label)];
            }
    g_keys[a][k] = name;
    if (!g_keys[a][0].length) { g_keys[a][0] = g_keys[a][1]; g_keys[a][1] = @""; }
    save_keys();
    [self keysRefresh];
    [self keysSay:moved.count ? [NSString stringWithFormat:@"%@ is now %s (taken off %@).", key_label(name), ACTIONS[a].label,
                                 [moved componentsJoinedByString:@", "]]
                              : [NSString stringWithFormat:@"%@ is now %s.", key_label(name), ACTIONS[a].label]];
}
- (void)slotClicked:(NSButton*)b {
    _listen = (int)b.tag - K_SLOT;
    [self keysRefresh];
    [self keysSay:[NSString stringWithFormat:@"Press the key or mouse button for %s (Esc cancels).", ACTIONS[_listen / 2].label]];
}
- (void)keysReset:(id)sender {
    _listen = -1;
    default_keys();
    save_keys();
    [self keysRefresh];
    [self keysSay:@"Back to the default keys (mac/input.toml's)."];
}
- (void)keysDone:(id)sender { [_keysPanel close]; }
// Keys and mouse buttons while the Controls window is up: nil = the event was used here.
- (NSEvent*)keysEvent:(NSEvent*)e {
    if (e.window != _keysPanel) return e;
    BOOL mouse = e.type == NSEventTypeLeftMouseDown || e.type == NSEventTypeRightMouseDown || e.type == NSEventTypeOtherMouseDown;
    if (_listen < 0) {
        if (e.type == NSEventTypeRightMouseDown) {   // right-click a slot: clear it
            NSView* cv = _keysPanel.contentView;
            NSView* hit = [cv hitTest:[cv.superview convertPoint:e.locationInWindow fromView:nil]];
            if ([hit isKindOfClass:NSButton.class] && hit.tag >= K_SLOT) {
                int slot = (int)hit.tag - K_SLOT, a = slot / 2;
                g_keys[a][slot % 2] = @"";
                if (!g_keys[a][0].length) { g_keys[a][0] = g_keys[a][1]; g_keys[a][1] = @""; }
                save_keys();
                [self keysRefresh];
                [self keysSay:[NSString stringWithFormat:@"%s%@", ACTIONS[a].label, g_keys[a][0].length ? @": one key less." : @" has no key now."]];
                return nil;
            }
        }
        return e;
    }
    NSString* name = nil;
    if (mouse) {
        static NSString* const btn[] = {@"LMB", @"RMB", @"MMB", @"MB4", @"MB5"};
        if (e.buttonNumber >= 0 && e.buttonNumber < 5) name = btn[e.buttonNumber];
    } else if (e.type == NSEventTypeKeyDown) {
        if (e.keyCode == 0x35) { _listen = -1; [self keysRefresh]; [self keysSay:@"Cancelled."]; return nil; }
        name = key_name_of_code(e.keyCode);
    } else if (e.type == NSEventTypeFlagsChanged) {
        NSEventModifierFlags f = e.modifierFlags & (NSEventModifierFlagShift | NSEventModifierFlagControl | NSEventModifierFlagOption);
        if (!f) return nil;                          // a modifier going up
        name = key_name_of_code(e.keyCode);
        if (!name) return e;                         // Command, Caps Lock, fn
    }
    if (!name) { [self keysSay:@"That key cannot be used (Esc and Command free the mouse in the game). Pick another one."]; return nil; }
    [self bind:name];
    return nil;
}
- (void)buildKeysPanel {
    const CGFloat LW = 186, SW = 104, CW = LW + 2 * SW, RH = 30, TOP = 58, P = 16;
    const int ROWS = (N_ACTIONS + 1) / 2;
    const CGFloat cw = P + 2 * CW + 24 + P;
    NSView* v = [[Flipped alloc] initWithFrame:NSMakeRect(0, 0, cw, 100)];
    [self label:@"Click a slot, then press the key or mouse button for it. Right-click a slot to clear it. Two keys per action; a key goes "
                @"to one action only. Fixed: Esc and Command free the mouse; the scroll wheel switches spells and items. A DualSense, "
                @"DualShock 4 or Xbox controller always works too."
             at:NSMakeRect(P, 12, cw - 2 * P, TOP - 18) size:11 weight:NSFontWeightRegular color:nil in:v];
    for (int a = 0; a < N_ACTIONS; a++) {
        int col = a / ROWS, row = a % ROWS;
        CGFloat x = P + col * (CW + 24), y = TOP + row * RH;
        [self label:@(ACTIONS[a].label) at:NSMakeRect(x, y + 5, LW - 6, 18) size:13 weight:NSFontWeightRegular color:nil in:v];
        for (int k = 0; k < 2; k++) {
            NSButton* b = [self button:@"" at:NSMakeRect(x + LW + k * SW, y, SW - 2, 28) action:@selector(slotClicked:) in:v];
            b.tag = K_SLOT + a * 2 + k;
            b.font = [NSFont systemFontOfSize:11];
        }
    }
    CGFloat y = TOP + ROWS * RH + 8;
    _keysStatus = [self label:@"" at:NSMakeRect(P, y, cw - 2 * P, 32) size:12 weight:NSFontWeightRegular color:NSColor.secondaryLabelColor in:v];
    y += 38;
    [self button:@"Reset to defaults" at:NSMakeRect(P - 6, y, 160, 30) action:@selector(keysReset:) in:v];
    NSButton* done = [self button:@"Done" at:NSMakeRect(cw - P + 6 - 100, y, 100, 30) action:@selector(keysDone:) in:v];
    done.keyEquivalent = @"\r";
    y += 30 + 14;
    v.frame = NSMakeRect(0, 0, cw, y);
    _keysPanel = [[NSPanel alloc] initWithContentRect:v.frame styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                                              backing:NSBackingStoreBuffered defer:NO];
    _keysPanel.title = @"Controls - keyboard and mouse";
    _keysPanel.contentView = v;
    _keysPanel.releasedWhenClosed = NO;
    _keysPanel.delegate = self;
    _listen = -1;
    [self keysRefresh];
    [self keysSay:@"The game reads these keys from cache/launcher_input.toml, written when you press PLAY."];
}
- (IBAction)showControls:(id)sender {
    if (_keysPanel.visible) { [_keysPanel makeKeyAndOrderFront:nil]; return; }
    [self buildKeysPanel];
    NSRect f = _window.frame;
    [_keysPanel setFrameTopLeftPoint:NSMakePoint(f.origin.x + 20, NSMaxY(f) - 20)];
    __weak App* me = self;
    _keyMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown | NSEventMaskFlagsChanged | NSEventMaskLeftMouseDown |
                                                                NSEventMaskRightMouseDown | NSEventMaskOtherMouseDown
                                                        handler:^NSEvent*(NSEvent* e) { return [me keysEvent:e]; }];
    [_keysPanel makeKeyAndOrderFront:nil];
}
- (void)windowWillClose:(NSNotification*)n {
    if (n.object == _keysPanel) {
        if (_keyMonitor) { [NSEvent removeMonitor:_keyMonitor]; _keyMonitor = nil; }
        _listen = -1;
    } else if (n.object == _window && _state == StInstalled) {
        [self readOptions];
        save_settings();
    }
}
- (IBAction)reinstall:(id)s {
    NSAlert* a = [NSAlert new];
    a.messageText = @"Reinstall / Update";
    a.informativeText = g_managed
        ? @"Downloads the newest Unhollowed tools and rebuilds what changed. Your saves and the copied game files are kept. "
          @"(To copy the game from the disc again, delete the game folder inside the install folder first.)"
        : @"Runs the install again in this folder and rebuilds what changed. Your saves and the copied game files are kept. "
          @"(Update this folder's sources yourself, e.g. with git pull.)";
    [a addButtonWithTitle:@"Reinstall"];
    [a addButtonWithTitle:@"Cancel"];
    if ([a runModal] != NSAlertFirstButtonReturn) return;
    _update = YES;
    [self beginRun];
    [self advance];
}

// ---- app ----
- (void)buildMenu {
    NSMenu* bar = [NSMenu new];
    NSMenuItem* appItem = [bar addItemWithTitle:@"" action:nil keyEquivalent:@""];
    NSMenu* am = [NSMenu new];
    [am addItemWithTitle:@"About Unhollowed" action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
    [am addItem:NSMenuItem.separatorItem];
    [am addItemWithTitle:@"Hide Unhollowed" action:@selector(hide:) keyEquivalent:@"h"];
    [am addItemWithTitle:@"Quit Unhollowed" action:@selector(terminate:) keyEquivalent:@"q"];
    appItem.submenu = am;
    NSMenuItem* fileItem = [bar addItemWithTitle:@"" action:nil keyEquivalent:@""];
    NSMenu* file = [[NSMenu alloc] initWithTitle:@"File"];
    [file addItemWithTitle:@"Choose Disc Image..." action:@selector(chooseImage:) keyEquivalent:@"o"].target = self;
    [file addItemWithTitle:@"Open Game Folder" action:@selector(openFolder:) keyEquivalent:@""].target = self;
    [file addItemWithTitle:@"Show Install Log" action:@selector(showInstallLog:) keyEquivalent:@"l"].target = self;
    [file addItem:NSMenuItem.separatorItem];
    [file addItemWithTitle:@"Controls..." action:@selector(showControls:) keyEquivalent:@"k"].target = self;
    [file addItemWithTitle:@"Check for Updates..." action:@selector(checkForUpdates:) keyEquivalent:@""].target = self;
    [file addItemWithTitle:@"Report a Problem..." action:@selector(reportProblem:) keyEquivalent:@""].target = self;
    [file addItemWithTitle:@"Reinstall / Update..." action:@selector(reinstall:) keyEquivalent:@""].target = self;
    [file addItem:NSMenuItem.separatorItem];
    [file addItemWithTitle:@"Close" action:@selector(performClose:) keyEquivalent:@"w"];
    fileItem.submenu = file;
    NSMenuItem* e = [bar addItemWithTitle:@"" action:nil keyEquivalent:@""];
    NSMenu* edit = [[NSMenu alloc] initWithTitle:@"Edit"];
    [edit addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [edit addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [edit addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    [edit addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
    e.submenu = edit;
    NSApp.mainMenu = bar;
}
- (BOOL)validateMenuItem:(NSMenuItem*)item {
    if (item.action == @selector(chooseImage:)) return _state == StNotInstalled;
    if (item.action == @selector(openFolder:)) return exists(g_root);
    if (item.action == @selector(showInstallLog:)) return exists(log_path());
    if (item.action == @selector(showControls:) || item.action == @selector(reinstall:) || item.action == @selector(checkForUpdates:))
        return _state == StInstalled && !_game && !_checking;
    return YES;
}
- (void)snapshot:(NSString*)path { [self snapshotView:_window.contentView to:path]; }
- (void)snapshotView:(NSView*)v to:(NSString*)path {
    [v layoutSubtreeIfNeeded];
    [v displayIfNeeded];
    NSBitmapImageRep* rep = [v bitmapImageRepForCachingDisplayInRect:v.bounds];
    [v cacheDisplayInRect:v.bounds toBitmapImageRep:rep];
    [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:path atomically:YES];
}
- (void)fakeState:(NSString*)st {   // --snapshot: the window in a state, with made-up progress
    if ([st isEqual:@"installing"] || [st isEqual:@"failed"]) {
        _plan = [NSMutableArray arrayWithArray:@[@"deps", @"venv", @"game", @"firmware", @"decrypt", @"toolkit", @"lift", @"build"]];
        _started = [NSDate dateWithTimeIntervalSinceNow:-754];
        _showLog = YES;
        [self logScrollNeeded];
        for (NSString* l in @[@"==> deps (build tools)", @"  cmake 4.1.2, ninja 1.13.1, Python 3.12.8", @"==> venv (Python environment)",
                              @"==> game (files from your disc image)", @"  already extracted (game/)",
                              @"==> firmware (dev_flash/ from the disc's PS3 update)", @"==> decrypt (EBOOT.BIN -> EBOOT.elf)",
                              @"  EBOOT.elf ok", @"==> toolkit (ps3recomp + this port's patches)", @"==> build (cmake + ninja -> port/build_mac)",
                              @"[1834/4112] Building CXX object CMakeFiles/DarkSoulsRecomp.dir/ppu_recomp_031.cpp.o"])
            [self log:l];
        _state = StInstalling;
        if ([st isEqual:@"failed"]) {
            _lastError = @"the build failed (see above)";
            _failedStep = @"build";
            _state = StFailed;
        }
    } else if ([st isEqual:@"waiting"]) {   // waited 21 minutes for Homebrew
        _plan = [NSMutableArray array];
        _started = [NSDate dateWithTimeIntervalSinceNow:-1290];
        _waitKind = @"brew"; _waitStarted = _started; _waitTimedOut = YES; _phaseText = [self waitText];
        _state = StInstalling;
    } else if ([st isEqual:@"installed"]) _state = StInstalled;
    else _state = StNotInstalled;
}
- (void)applicationDidFinishLaunching:(NSNotification*)n {
    NSApp.applicationIconImage = app_icon();
    [self buildMenu];
    _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, W, 400)
                                          styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable
                                            backing:NSBackingStoreBuffered defer:NO];
    _window.title = @"Unhollowed";
    _window.delegate = self;
    _window.releasedWhenClosed = NO;
    NSString* img = g_set[@"image"];
    if (img && exists(img)) { _image = img; _keyHex = g_set[@"key"]; if (!_keyHex) [self takeFile:img]; else [self checkImage]; }
    if (_image && !_keySource) { NSString* k = key_file_next_to(_image); if (k && [hex_key_from_file(k) isEqual:_keyHex]) _keySource = k; }
    _stepIdx = -1;
    _state = installed() ? StInstalled : StNotInstalled;
    NSArray<NSString*>* args = NSProcessInfo.processInfo.arguments;
    NSUInteger si = [args indexOfObject:@"--snapshot"], ss = [args indexOfObject:@"--state"], sm = [args indexOfObject:@"--image"],
               sk = [args indexOfObject:@"--snapshot-controls"];
    if (sk != NSNotFound && sk + 1 < args.count) {   // test: the Controls window
        [self buildKeysPanel];
        [self snapshotView:_keysPanel.contentView to:args[sk + 1]];
        exit(0);
    }
    if (sm != NSNotFound && sm + 1 < args.count) { _image = nil; _keyHex = nil; _keySource = nil; [self takeFile:args[sm + 1]]; }
    if (si != NSNotFound && si + 1 < args.count) {
        if (ss != NSNotFound && ss + 1 < args.count) [self fakeState:args[ss + 1]];
        [self rebuild];
        [self snapshot:args[si + 1]];
        exit(0);
    }
    [self rebuild];
    [_window center];
    [_window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    if ([args containsObject:@"--install"]) [self install:nil];   // tests: click Install
}
- (void)applicationDidBecomeActive:(NSNotification*)n {
    if (_state == StNotInstalled && _window.visible) {
        if (installed()) _state = StInstalled;
        [self rebuild];   // the prerequisites may have changed meanwhile
    }
}
- (BOOL)application:(NSApplication*)a openFile:(NSString*)f {
    if (_state == StNotInstalled) [self takeFile:f];
    return YES;
}
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication*)a {
    if (_state != StInstalling) return NSTerminateNow;
    NSAlert* al = [NSAlert new];
    al.messageText = @"Stop the install and quit?";
    al.informativeText = @"Nothing is lost: open Unhollowed again and click Continue Install to pick up where it stopped.";
    [al addButtonWithTitle:@"Quit"];
    [al addButtonWithTitle:@"Keep installing"];
    if ([al runModal] != NSAlertFirstButtonReturn) return NSTerminateCancel;
    _cancelled = YES;
    [self killTask];
    return NSTerminateNow;
}
// While the game runs the app stays (windowless) to show the window again, or the crash report, when it ends.
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication*)a { return _state != StInstalling && _game == nil; }
- (BOOL)applicationSupportsSecureRestorableState:(NSApplication*)a { return YES; }
@end

static int print_status(void) {
    NSArray* miss = brew_prefix() ? missing_packages() : @[@"(no Homebrew)"];
    printf("root: %s\nmanaged clone: %s\nsources present: %s\ninstalled: %s\ngame extracted: %s\npartly installed: %s\n"
           "app translocated, original unknown: %s\ninstall running elsewhere: %d\ncommand line tools: %s\nhomebrew: %s\nmissing packages: %s\npython: %s\n"
           "free: %.1f GB, needed: %.1f GB\nsettings: %s\nlog: %s\n",
           g_root.UTF8String, g_managed ? "yes" : "no", have_sources() ? "yes" : "no", installed() ? "yes" : "no",
           game_extracted() ? "yes" : "no", partly_installed() ? "yes" : "no", g_translocated ? "yes" : "no", install_running_elsewhere(),
           clt_installed() ? "yes" : "no", (brew_prefix() ?: @"no").UTF8String,
           miss.count ? [miss componentsJoinedByString:@" "].UTF8String : "none", (find_python() ?: @"none").UTF8String,
           free_bytes() / kGB, needed_bytes(nil) / kGB, settings_path().UTF8String, log_path().UTF8String);
    return 0;
}

// --print-play-env: what PLAY would run, with the variables it sets or clears for mac/play.sh (it also writes the
// key map, as PLAY does). Nothing is started.
static int print_play_env(void) {
    NSDictionary* base = NSProcessInfo.processInfo.environment;
    NSDictionary* e = play_env(YES);
    printf("cwd: %s\ncommand: /bin/sh %s\n", g_root.UTF8String, at(@"mac/play.sh").UTF8String);
    for (NSString* k in [e.allKeys sortedArrayUsingSelector:@selector(compare:)])
        if (![k isEqual:@"PATH"] && ![base[k] isEqual:e[k]]) printf("set   %s=%s\n", k.UTF8String, [e[k] UTF8String]);
    for (NSString* k in [base.allKeys sortedArrayUsingSelector:@selector(compare:)])
        if (!e[k]) printf("unset %s\n", k.UTF8String);
    NSString* bad = nil, *why = name_problem(g_set[@"name"]);
    if (!parse_extra(g_set[@"extra"], [NSMutableArray array], &bad)) printf("blocked: extra setting \"%s\" is not NAME=value\n", bad.UTF8String);
    if (why) printf("blocked: %s\n", why.UTF8String);
    if (!installed()) printf("blocked: not installed\n");
    return 0;
}

int main(int argc, const char** argv) {
    @autoreleasepool {
        for (int i = 1; i + 1 < argc; i++)
            if (!strcmp(argv[i], "--iconset")) return write_iconset(@(argv[i + 1]));
        find_root();
        load_settings();
        for (int i = 1; i < argc; i++) {
            if (!strcmp(argv[i], "--status")) return print_status();
            if (!strcmp(argv[i], "--disc-status") && i + 1 < argc) {   // test: what the app reads from an image
                printf("%s\n", disc_status(@(argv[i + 1])).UTF8String);
                return 0;
            }
            if (!strcmp(argv[i], "--print-play-env")) return print_play_env();
            if (!strcmp(argv[i], "--report-only")) {   // test: makes the report zip and prints its path
                NSString* why = nil, *zip = make_report(&why);
                if (!zip) { fprintf(stderr, "%s\n", why.UTF8String); return 1; }
                printf("%s\n", zip.UTF8String);
                return 0;
            }
            if (!strcmp(argv[i], "--check-updates")) {   // test: what Check for updates finds (--no-fetch: without git fetch)
                BOOL fetch = !(i + 1 < argc && !strcmp(argv[i + 1], "--no-fetch"));
                NSDictionary* r = update_check(fetch);
                printf("upstream: %s\nbehind: %d\nahead: %d\n", [r[@"upstream"] ?: @"-" UTF8String], [r[@"behind"] intValue], [r[@"ahead"] intValue]);
                printf("offer: %s\n", r[@"error"] ? [r[@"error"] UTF8String] : [r[@"behind"] intValue] > 0 ? "git pull --ff-only, then mac/install.sh" : "none (up to date)");
                return 0;
            }
            if (!strcmp(argv[i], "--key-of") && i + 1 < argc) {   // test: the key the app would use for an image
                NSString* k = key_file_next_to(@(argv[i + 1]));
                printf("%s %s\n", (k ?: @"-").UTF8String, (k ? hex_key_from_file(k) : @"-").UTF8String);
                return 0;
            }
        }
        NSApplication* app = [NSApplication sharedApplication];
        app.activationPolicy = NSApplicationActivationPolicyRegular;
        App* d = [App new];
        app.delegate = d;
        [app run];
    }
    return 0;
}
