#!/usr/bin/env python3
"""win_thread_sample.py -- where a running DarkSoulsRecomp.exe's threads spend their time (Windows).

    python tools/win_thread_sample.py threads [secs=3]
        CPU % of a core per thread over <secs>, with the thread names the runtime sets
        ("rsx render", "spu edge job", "spu job", "ppu HighGraphics", ...).
    python tools/win_thread_sample.py sample <thread name part | tid> [samples=2000] [interval_ms=2]
        Suspends the matching threads every interval, reads RIP, resumes, and names it from the linker map
        (port/build/DarkSoulsRecomp.map, DS_LINK_MAP=ON) or the DLL's exports (ntdll waits / yields named).
        Samples outside the exe also get the first exe functions found on the stack (a scan, not an unwind:
        the callers are a hint).

Leaf-function profile only. A short suspend per sample; the game keeps running. (2026-12-05: found the
render thread's scalar vertex fetch at Firelink, docs/WINDOWS.md "Speed".)
"""
import bisect, collections, ctypes, ctypes.wintypes as W, os, re, struct, subprocess, sys, time

k32 = ctypes.windll.kernel32
psapi = ctypes.windll.psapi
k32.OpenThread.restype = W.HANDLE
k32.OpenProcess.restype = W.HANDLE
GTD = k32.GetThreadDescription
GTD.argtypes = [W.HANDLE, ctypes.POINTER(ctypes.c_wchar_p)]
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


class TE32(ctypes.Structure):
    _fields_ = [('size', W.DWORD), ('usage', W.DWORD), ('tid', W.DWORD), ('pid', W.DWORD),
                ('base_pri', W.LONG), ('delta_pri', W.LONG), ('flags', W.DWORD)]


def game_pid():
    out = subprocess.run(['tasklist', '/FI', 'IMAGENAME eq DarkSoulsRecomp.exe', '/NH'],
                         capture_output=True, text=True).stdout.split()
    if 'DarkSoulsRecomp.exe' not in out:
        sys.exit('DarkSoulsRecomp.exe is not running')
    return int(out[out.index('DarkSoulsRecomp.exe') + 1])


def thread_ids(pid):
    snap = k32.CreateToolhelp32Snapshot(4, 0)
    te = TE32(); te.size = ctypes.sizeof(TE32)
    out = []
    ok = k32.Thread32First(snap, ctypes.byref(te))
    while ok:
        if te.pid == pid:
            out.append(te.tid)
        ok = k32.Thread32Next(snap, ctypes.byref(te))
    k32.CloseHandle(snap)
    return out


def thread_name(h):
    d = ctypes.c_wchar_p()
    return d.value if GTD(h, ctypes.byref(d)) >= 0 and d.value else ''


def cpu_times(pid):
    r = {}
    for t in thread_ids(pid):
        h = k32.OpenThread(0x0800, False, t)
        if not h:
            continue
        c, e, kt, ut = W.FILETIME(), W.FILETIME(), W.FILETIME(), W.FILETIME()
        k32.GetThreadTimes(h, ctypes.byref(c), ctypes.byref(e), ctypes.byref(kt), ctypes.byref(ut))
        ft = lambda x: (x.dwHighDateTime << 32) | x.dwLowDateTime
        r[t] = (ft(kt) + ft(ut), thread_name(h))
        k32.CloseHandle(h)
    return r


def cmd_threads(secs):
    pid = game_pid()
    a = cpu_times(pid); time.sleep(secs); b = cpu_times(pid)
    rows = sorted(((b[t][0] - a[t][0]) / (secs * 1e5), t, b[t][1]) for t in b if t in a)[::-1]
    print('total %.0f%% of a core' % sum(r[0] for r in rows))
    for pct, t, n in rows[:24]:
        print('%6.1f%%  %6d  %s' % (pct, t, n))


def pe_exports(path):
    b = open(path, 'rb').read()
    pe = struct.unpack_from('<I', b, 0x3c)[0]
    nsec = struct.unpack_from('<H', b, pe + 6)[0]
    opt = pe + 24
    osz = struct.unpack_from('<H', b, pe + 20)[0]
    dd = opt + (112 if struct.unpack_from('<H', b, opt)[0] == 0x20b else 96)
    erva = struct.unpack_from('<I', b, dd)[0]
    secs = [struct.unpack_from('<8sIIII', b, opt + osz + i * 40) for i in range(nsec)]

    def off(r):
        for _, vs, va, rs, ro in secs:
            if va <= r < va + max(vs, rs):
                return r - va + ro
    e = off(erva)
    nf, nn, af, an, ao = struct.unpack_from('<IIIII', b, e + 20)
    funcs = struct.unpack_from('<%dI' % nf, b, off(af))
    names = struct.unpack_from('<%dI' % nn, b, off(an))
    ords = struct.unpack_from('<%dH' % nn, b, off(ao))
    out = []
    for i in range(nn):
        o = off(names[i])
        out.append((funcs[ords[i]], b[o:b.index(b'\0', o)].decode()))
    out.sort()
    return out


def cmd_sample(want, n, interval_ms):
    pid = game_pid()
    syms = []
    pat = re.compile(r'^\s*[0-9a-fA-F]{4}:[0-9a-fA-F]{8}\s+(\S+)\s+([0-9a-fA-F]{16})\s')
    for line in open(os.path.join(ROOT, 'port', 'build', 'DarkSoulsRecomp.map'), errors='replace'):
        m = pat.match(line)
        if m:
            syms.append((int(m.group(2), 16), m.group(1)))
    syms.sort()
    addrs = [a for a, _ in syms]
    hp = k32.OpenProcess(0x0410, False, pid)
    mods = (W.HMODULE * 1024)(); need = W.DWORD()
    psapi.EnumProcessModules(W.HANDLE(hp), mods, ctypes.sizeof(mods), ctypes.byref(need))

    class MI(ctypes.Structure):
        _fields_ = [('base', ctypes.c_void_p), ('size', W.DWORD), ('entry', ctypes.c_void_p)]
    modl = []
    for m in mods[:need.value // 8]:
        if not m:
            continue
        mi = MI(); psapi.GetModuleInformation(W.HANDLE(hp), W.HMODULE(m), ctypes.byref(mi), ctypes.sizeof(mi))
        nb = ctypes.create_unicode_buffer(260); psapi.GetModuleFileNameExW(W.HANDLE(hp), W.HMODULE(m), nb, 260)
        modl.append((mi.base, mi.base + mi.size, nb.value))
    delta = modl[0][0] - 0x140000000   # the exe is the first module; the map's addresses use its preferred base
    exports = {}

    def dll_name(a):
        for b0, e0, path in modl:
            if b0 <= a < e0:
                name = os.path.basename(path)
                if path not in exports:
                    try: exports[path] = pe_exports(path)
                    except Exception: exports[path] = []
                ex = exports[path]
                i = bisect.bisect_right([x for x, _ in ex], a - b0) - 1
                return '%s!%s+%x' % (name, ex[i][1], a - b0 - ex[i][0]) if i >= 0 else '%s+%x' % (name, a - b0)
        return 'unknown'

    def exe_name(r):
        j = bisect.bisect_right(addrs, r) - 1
        return syms[j][1] if j >= 0 else '?'
    hs = []
    for t in thread_ids(pid):
        h = k32.OpenThread(0x0002 | 0x0008 | 0x0040 | 0x0800, False, t)
        if not h:
            continue
        name = thread_name(h)
        if (want.isdigit() and int(want) == t) or (not want.isdigit() and want in name):
            hs.append((h, name, t))
        else:
            k32.CloseHandle(h)
    if not hs:
        sys.exit('no thread matches %r' % want)
    print('threads:', ', '.join('%s (%d)' % (nm, t) for _, nm, t in hs))
    buf = ctypes.create_string_buffer(1232 + 16)
    ctx = ctypes.addressof(buf) + (-ctypes.addressof(buf)) % 16
    hits, callers, rips, total = collections.Counter(), collections.Counter(), collections.Counter(), 0
    lo, hi = addrs[0], addrs[-1] + 0x200000
    for _ in range(n):
        for h, _, _ in hs:
            if k32.SuspendThread(h) == 0xFFFFFFFF:
                continue
            ctypes.c_uint32.from_address(ctx + 0x30).value = 0x100001   # CONTEXT_CONTROL
            if k32.GetThreadContext(h, ctypes.c_void_p(ctx)):
                rip = ctypes.c_uint64.from_address(ctx + 0xF8).value
                rsp = ctypes.c_uint64.from_address(ctx + 0x98).value
                if lo <= rip - delta < hi:
                    hits[exe_name(rip - delta)] += 1
                    rips[rip - delta] += 1
                else:
                    nm = dll_name(rip)
                    hits[nm] += 1
                    stk = (ctypes.c_uint64 * 96)(); got = ctypes.c_size_t()
                    if k32.ReadProcessMemory(W.HANDLE(hp), ctypes.c_void_p(rsp), stk, ctypes.sizeof(stk), ctypes.byref(got)):
                        chain = [exe_name(q - delta) for q in stk if lo <= q - delta < hi][:3]
                        callers[nm + ' <- ' + ' <- '.join(chain)] += 1
                total += 1
            k32.ResumeThread(h)
        time.sleep(interval_ms / 1000.0)
    print('samples', total)
    for nm, c in hits.most_common(40):
        print('%5.1f%% %s' % (100.0 * c / total, nm))
    if callers:
        print('--- samples outside the exe, with exe functions found on the stack')
        for nm, c in callers.most_common(15):
            print('%5.1f%% %s' % (100.0 * c / total, nm))
    # WTS_RIPS=<file>: every exe sample's address (preferred base 0x140000000) with its count and function, for
    # an instruction-level look with llvm-objdump --start-address/--stop-address.
    out = os.environ.get('WTS_RIPS')
    if out:
        with open(out, 'w') as f:
            for r, c in sorted(rips.items()):
                f.write('%x %d %s\n' % (r, c, exe_name(r)))


if __name__ == '__main__':
    if len(sys.argv) >= 2 and sys.argv[1] == 'threads':
        cmd_threads(float(sys.argv[2]) if len(sys.argv) > 2 else 3.0)
    elif len(sys.argv) >= 3 and sys.argv[1] == 'sample':
        cmd_sample(sys.argv[2], int(sys.argv[3]) if len(sys.argv) > 3 else 2000,
                   float(sys.argv[4]) if len(sys.argv) > 4 else 2.0)
    else:
        sys.exit(__doc__)
