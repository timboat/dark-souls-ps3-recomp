"""Pack what a bug report needs into one zip to attach to a GitHub issue.

usage: python tools/make_report.py [--no-open]
Run by REPORT.bat (Windows), mac/report.command and Unhollowed.app's "Report a problem" (macOS).

logs/report_<date_time>.zip (DSR_LOG_DIR instead of logs/ when set) holds:
  system.txt      version, commit, patch hash, OS, CPU, RAM, GPU + driver, display, free disk, settings, DSR_/LD_/PS3_ env
  logs/           the last two runs' logs (and on a Mac the launcher's and the install's); big ones keep head and tail
  crash/          crash dumps and crash / hang text, Windows' own crash records, macOS crash reports
  perf/<run>/     the two newest hitch recordings and tools/perf_report.py's summary of each
Only the files named above are read: never saves, game files or keys. The account name, full name, home folder and
machine name are replaced in every file (crash dumps too); in text also long hex strings (key-sized), the typed character name,
online IDs, IP addresses of online play and e-mail addresses.
"""
import base64, ctypes, datetime, glob, hashlib, json, os, platform, plistlib, re, shutil, socket, subprocess, sys
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ISSUES = 'https://github.com/timboat/dark-souls-ps3-recomp/issues/new'
WINDOWS = sys.platform == 'win32'
MAC = sys.platform == 'darwin'
ZIP_LIMIT = 24 * 1024 * 1024        # GitHub takes attachments up to 25 MB
LOG_HEAD = 1024 * 1024              # of a big log: the start (start-up, black screens) ...
LOG_TAIL = 3 * 1024 * 1024          # ... and the end (what went wrong)
PERF_MAX = 8 * 1024 * 1024
DUMP_MAX = 32 * 1024 * 1024         # one crash dump, before compression
ENV_PREFIXES = ('DSR_', 'LD_', 'PS3_', 'DES_', 'SPU_', 'RSX_')
NAME_VARS = ('DSR_NAME', 'OSK_TEXT')          # the character name: people use their own
LONG_HEX = re.compile(r'(?<![0-9A-Za-z])(?:0x)?[0-9A-Fa-f]{32,}(?![0-9A-Za-z])')
KEY_ARG = re.compile(r'(?i)(--key[ =]+|\b(?:DSR_KEY|PS3_RIF_KEY)\s*=\s*)("[^"\r\n]*"|\S+)')
MAC_IDS = re.compile(r'(?i)("?(?:crashReporterKey|Anonymous UUID|sleepWakeUUID|bootSessionUUID)"?\s*:\s*)("[^"\r\n]*"|[0-9A-F-]+)')
# What the game itself logs about the person: the typed character name, an online ID, and online play's lines (IDs
# and IP addresses, other players' too).
TYPED = re.compile(r'(?m)(\[cellOskDialog\] (?:typed|Initial text:) )".*"')
NP_USER = re.compile(r'(username=)"(?!(?:PS3Player|PSNPlayer)")[^\r\n]*"')
ONLINE_LINE = re.compile(r'(?m)^\[(?:psnr|sceNpMatching2)\].*$')
NAME_ARG = re.compile(r'\b((?:DSR_NAME|OSK_TEXT)=)("[^"\r\n]*"|[^\r\n]+?(?=$|\s+\w+=))', re.M)
EMAIL = re.compile(r'(?<![\w.+-])[\w.+-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}')
ONEDRIVE = re.compile(r'(OneDrive - )[^\\/\r\n"\']+')         # a work account's folder names the company
# C:\Users\<name>, /Users/<name>, /home/<name> (with JSON's \/ too), whoever's it is. Not the PS3's own
# /dev_hdd0/home/00000001, nor the shared profiles.
USER_DIR = re.compile(r'(?i)([\\/]+(?:users|home)[\\/]+)(?!\d{8}(?!\d))(?!(?:public|shared|default)[\\/])(?!%)'
                      r'([^\\/\r\n"<>|:*?]+(?=[\\/])|[^\\/\s"\'<>|:;,*?)\]]+)')
UNC = re.compile(r'(?<![\\\w:])\\\\(?![?.\\%])[\w.-]+(?=\\)')


def online_line(m):
    s = re.sub(r'\b(?:\d{1,3}\.){3}\d{1,3}\b', '<ip>', m.group(0))
    s = re.sub(r'"[^"]*"(?! is not)', '"<name>"', s)
    s = re.sub(r'(room \d+: )\S+(?= (?:joined|left))', r'\1<name>', s)
    s = re.sub(r'(signaling: member \d+ \()[^)]*\)', r'\1<name>)', s)
    return re.sub(r'(connected to |could not reach )[^ :]+(?=:\d)', r'\1<server>', s)


# ------------------------------------------------------------------------------------------------
# Redaction
# ------------------------------------------------------------------------------------------------
def run(args, timeout=30):
    """A tool's output as text, '' when it is missing or fails to start."""
    try:
        r = subprocess.run(args, capture_output=True, timeout=timeout, cwd=ROOT)
        return r.stdout.decode('utf-8', 'replace').strip()
    except (OSError, subprocess.SubprocessError):
        return ''


def short_path(p):
    """The 8.3 form of a Windows path (C:\\Users\\JEANPI~1); '' if there is none."""
    try:
        buf = ctypes.create_unicode_buffer(1024)
        n = ctypes.windll.kernel32.GetShortPathNameW(p, buf, 1024)
        return buf.value if 0 < n < 1024 and buf.value.lower() != p.lower() else ''
    except (AttributeError, OSError):
        return ''


def identities():
    """(home folders, account names, machine names) of this computer."""
    home = os.path.expanduser('~')
    homes = {home, os.environ.get('HOME') or '', os.environ.get('USERPROFILE') or ''}
    homes |= {short_path(h) for h in list(homes) if h}
    users = {os.environ.get('USERNAME') or '', os.environ.get('USER') or '', os.path.basename(home)}
    hosts = {os.environ.get('COMPUTERNAME') or '', platform.node()}
    try:
        hosts.add(socket.gethostname())
    except OSError:
        pass
    if WINDOWS:
        try:                                                        # the account's full name (NameDisplay)
            buf, n = ctypes.create_unicode_buffer(512), ctypes.c_ulong(512)
            if ctypes.windll.secur32.GetUserNameExW(3, buf, ctypes.byref(n)):
                users.add(buf.value)
        except (AttributeError, OSError):
            pass
        users.add(os.path.basename(short_path(home)))
    else:
        try:
            import pwd
            me = pwd.getpwuid(os.getuid())
            users |= {me.pw_name, me.pw_gecos.split(',')[0]}
        except (ImportError, KeyError, OSError):
            pass
    if MAC:
        for k in ('ComputerName', 'LocalHostName', 'HostName'):
            hosts.add(run(['scutil', '--get', k]))
    hosts |= {h.split('.')[0] for h in list(hosts)}
    return ([h for h in homes if len(h) > 3], [u for u in users if len(u) > 2],
            [h for h in hosts if len(h) > 2 and h.lower() != 'localhost'])


def path_pattern(p):
    parts = [re.escape(x) for x in re.split(r'[\\/]+', p.rstrip('\\/'))]
    return r'[\\/]+'.join(parts)


class Redactor:
    def __init__(self, homes, users, hosts, secrets=(), names=()):
        self.rules = []                                             # (regex, replacement), longest first
        for h in sorted(set(homes), key=len, reverse=True):
            self.rules.append((re.compile(path_pattern(h) + r'(?![A-Za-z0-9])', re.I), '%HOME%'))
        words = [(s, '<secret>') for s in secrets] + [(h, '%COMPUTERNAME%') for h in hosts] + \
                [(u, '%USERNAME%') for u in users] + [(n, '<name>') for n in names]
        self.words = sorted({w for w in words if len(w[0]) > 2}, key=lambda w: (-len(w[0]), w[1]))

    def text(self, s):
        for rx, rep in self.rules:
            s = rx.sub(lambda m, rep=rep: rep, s)
        s = TYPED.sub(r'\1"<name>"', s)
        s = NP_USER.sub(r'\1"<name>"', s)
        s = ONLINE_LINE.sub(online_line, s)
        s = NAME_ARG.sub(r'\1<name>', s)
        s = EMAIL.sub('<email>', s)
        s = ONEDRIVE.sub(r'\1%ORG%', s)
        s = USER_DIR.sub(lambda m: m.group(1) + '%USERNAME%', s)
        s = UNC.sub(lambda m: '\\\\%SERVER%', s)
        for word, rep in self.words:
            s = re.sub(r'(?<![A-Za-z0-9])' + re.escape(word) + r'(?![A-Za-z0-9])', lambda m, rep=rep: rep, s,
                       flags=re.I)
        s = KEY_ARG.sub(lambda m: m.group(1) + '<secret>', s)
        s = MAC_IDS.sub(lambda m: m.group(1) + '"<id>"', s)
        s = LONG_HEX.sub('<hex>', s)
        return s

    def binary(self, data):
        """A crash dump: the same names overwritten in place (same length, so the dump still opens), in both the
        byte and the UTF-16 form."""
        def blank(m, step):
            return (b'x' if step == 1 else b'x\0') * (len(m.group(0)) // step)
        words = [w for w, _ in self.words]
        for enc, step in (('utf-8', 1), ('mbcs' if WINDOWS else 'latin-1', 1), ('utf-16-le', 2)):
            sep = r'[\\/]' if step == 1 else r'(?:\\\x00|/\x00)'
            for w in words:
                try:
                    pat = re.escape(w.encode(enc))
                except UnicodeError:
                    continue
                data = re.sub(pat, lambda m: blank(m, step), data, flags=re.I)
            # the profile folder of anyone else named in the dump
            prefix = (sep.encode() + b'(?:' + re.escape('Users'.encode(enc)) + b')' + sep.encode())
            unit = rb'[^\\/\x00:*?"<>|\r\n]' if step == 1 else rb'(?:[^\\/\x00:*?"<>|\r\n]\x00)'
            data = re.sub(b'(' + prefix + b')(' + unit + b'+)',
                          lambda m: m.group(1) + (b'x' if step == 1 else b'x\0') * (len(m.group(2)) // step),
                          data, flags=re.I)
        return data


def settings_plist():
    p = os.environ.get('UNHOLLOWED_SETTINGS') or os.path.expanduser(
        '~/Library/Application Support/Unhollowed/settings.plist')
    try:
        with open(p, 'rb') as f:
            d = plistlib.load(f)
        return d if isinstance(d, dict) else {}
    except Exception:                                               # missing or unreadable
        return {}


def make_redactor():
    homes, users, hosts = identities()
    settings = settings_plist() if MAC else {}
    secrets = [os.environ.get(k, '') for k in ('DSR_KEY', 'PS3_RIF_KEY')] + [str(settings.get('key') or '')]
    names = [os.environ.get(k, '') for k in NAME_VARS] + [str(settings.get('name') or '')]
    return Redactor(homes, users, hosts, [s for s in secrets if len(s) >= 16], names)


# ------------------------------------------------------------------------------------------------
# Reading
# ------------------------------------------------------------------------------------------------
def decode(data):
    """Log bytes as text. The game prints some paths in the ANSI code page: a line that is not UTF-8 is read in
    that one, so a name with accents is still recognised (and removed)."""
    out = []
    for ln in data.split(b'\n'):
        try:
            out.append(ln.decode('utf-8'))
        except UnicodeDecodeError:
            out.append(ln.decode('mbcs' if WINDOWS else 'latin-1', 'replace'))
    return '\n'.join(out).replace('\r', '')


def read_capped(path, head=LOG_HEAD, tail=LOG_TAIL):
    """The whole file, or its first `head` and last `tail` bytes (whole lines only, so no name is cut in half)."""
    with open(path, 'rb') as f:
        f.seek(0, 2)
        n = f.tell()
        f.seek(0)
        if n <= head + tail:
            return decode(f.read())
        a = f.read(head)
        f.seek(n - tail)
        b = f.read()
    a = a[:a.rfind(b'\n') + 1]
    b = b[b.find(b'\n') + 1:] if b'\n' in b else b''
    return '%s\n[... %d bytes left out ...]\n\n%s' % (decode(a), n - len(a) - len(b), decode(b))


def newest(patterns, count):
    files = [f for p in patterns for f in glob.glob(p) if os.path.isfile(f)]
    return sorted(set(files), key=os.path.getmtime, reverse=True)[:count]


def log_dir():
    return os.environ.get('DSR_LOG_DIR') or os.path.join(ROOT, 'logs')


def log_files():
    d = log_dir()
    files = [os.path.join(d, n) for n in ('last_run_err.txt', 'last_run_out.txt', 'last_run_err_prev.txt',
                                          'last_run_out_prev.txt', 'launcher_play.txt')]
    if MAC:
        install = os.environ.get('UNHOLLOWED_LOG') or os.path.expanduser('~/Library/Logs/Unhollowed/install.log')
        files += [install, os.path.join(os.path.dirname(install), 'install_prev.log')]
    return [f for f in files if os.path.isfile(f)]


# ------------------------------------------------------------------------------------------------
# system.txt
# ------------------------------------------------------------------------------------------------
def ps(cmd, timeout=40):
    """PowerShell's output, returned base64-encoded UTF-8 (a pipe in the console code page garbles other languages)."""
    out = run(['powershell', '-NoProfile', '-Command',
               '[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes((& { %s } | Out-String -Width 4096)))' % cmd],
              timeout)
    try:
        return base64.b64decode(out).decode('utf-8', 'replace').strip()
    except ValueError:
        return ''


def hardware_windows():
    L = []
    try:
        import winreg

        def reg(key, name):
            with winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE, key) as k:
                return str(winreg.QueryValueEx(k, name)[0]).strip()
        nt = r'SOFTWARE\Microsoft\Windows NT\CurrentVersion'
        build = reg(nt, 'CurrentBuild')
        product = reg(nt, 'ProductName')
        if int(build) >= 22000:
            product = product.replace('Windows 10', 'Windows 11')
        L.append('OS: %s, build %s (%s)' % (product, build, platform.machine()))
        L.append('CPU: ' + reg(r'HARDWARE\DESCRIPTION\System\CentralProcessor\0', 'ProcessorNameString'))
    except (ImportError, OSError, ValueError):
        L.append('OS: %s %s' % (platform.system(), platform.version()))
        L.append('CPU: ' + platform.processor())
    cores = ps('(Get-CimInstance Win32_Processor | Measure-Object NumberOfCores -Sum).Sum')
    L.append('Cores: %s physical, %d logical' % (cores or '?', os.cpu_count() or 0))

    class MS(ctypes.Structure):
        _fields_ = [('len', ctypes.c_ulong), ('load', ctypes.c_ulong)] + [(n, ctypes.c_ulonglong) for n in 'abcdefg']
    m = MS()
    m.len = ctypes.sizeof(MS)
    if ctypes.windll.kernel32.GlobalMemoryStatusEx(ctypes.byref(m)):
        L.append('RAM: %.1f GB (%.1f GB free)' % (m.a / 2 ** 30, m.b / 2 ** 30))
    gpus = ps('Get-CimInstance Win32_VideoController | ForEach-Object {'
              ' $mode = if ($_.CurrentRefreshRate) { " | {0}x{1} @ {2} Hz" -f $_.CurrentHorizontalResolution,'
              ' $_.CurrentVerticalResolution, $_.CurrentRefreshRate };'
              ' "$($_.Name) | driver $($_.DriverVersion)$mode" }')
    L += ['GPU: ' + g.strip() for g in gpus.splitlines() if g.strip()] or ['GPU: unknown']
    return L


def hardware_mac():
    def sysctl(name):
        return run(['sysctl', '-n', name]) or '?'
    L = ['OS: macOS %s (%s), %s' % (platform.mac_ver()[0], run(['sw_vers', '-buildVersion']), platform.machine()),
         'Mac: ' + sysctl('hw.model'), 'CPU: ' + sysctl('machdep.cpu.brand_string'),
         'Cores: %s physical, %d logical' % (sysctl('hw.physicalcpu'), os.cpu_count() or 0)]
    try:
        L.append('RAM: %.0f GB' % (int(sysctl('hw.memsize')) / 2 ** 30))
    except ValueError:
        pass
    try:                                        # chosen fields only: the full output has display serial numbers
        for g in json.loads(run(['system_profiler', '-json', 'SPDisplaysDataType'], 60))['SPDisplaysDataType']:
            L.append('GPU: %s, %s cores, %s' % (g.get('sppci_model', '?'), g.get('sppci_cores', '?'),
                                                g.get('spdisplays_mtlgpufamilysupport', '')))
            for d in g.get('spdisplays_ndrvs', []):
                L.append('Display: %s, %s' % (d.get('_spdisplays_pixels', '?'), d.get('_spdisplays_resolution', '?')))
    except (ValueError, KeyError, TypeError, AttributeError):
        L.append('GPU: unknown')
    return L


def patch_hash():
    """The stamp SETUP / mac/setup.sh give the two toolkit patches, and the one the toolkit here was made with."""
    h = hashlib.sha256()
    try:
        for n in ('ps3recomp-local.patch', 'darksouls-runtime.patch'):
            with open(os.path.join(ROOT, 'patches', n), 'rb') as f:
                h.update(f.read())
        have = h.hexdigest()[:16]
    except OSError:
        return 'unknown (patches/ missing)'
    try:
        with open(os.path.join(ROOT, 'deps', '.toolkit'), encoding='utf-8-sig') as f:
            built = f.read().strip()
    except OSError:
        built = ''
    return '%s; toolkit set up with %s' % (have, built or '(no deps/.toolkit)')


def env_lines(env):
    out = []
    for k in sorted(env, key=str.upper):
        u = k.upper()
        if u.startswith(ENV_PREFIXES) or u in NAME_VARS:
            hide = 'KEY' in u or u in NAME_VARS
            out.append('  %s=%s' % (k, '(set, not shown)' if hide else env[k]))
    return out


def system_info(red):
    L = []
    try:
        with open(os.path.join(ROOT, 'VERSION'), encoding='utf-8-sig') as f:
            L.append('Unhollowed version: ' + f.read().strip())
    except OSError:
        L.append('Unhollowed version: unknown')
    commit = run(['git', 'rev-parse', '--short', 'HEAD']) if os.path.isdir(os.path.join(ROOT, '.git')) else ''
    L.append('commit: ' + (commit or 'not a git checkout'))
    L.append('patch hash: ' + patch_hash())
    exe = os.path.join(ROOT, 'port', 'build' if WINDOWS else 'build_mac', 'DarkSoulsRecomp' + ('.exe' if WINDOWS else ''))
    L.append('game built: ' + (datetime.datetime.fromtimestamp(os.path.getmtime(exe)).strftime('%Y-%m-%d %H:%M')
                               if os.path.isfile(exe) else 'no'))
    L.append('report made: ' + datetime.datetime.now().strftime('%Y-%m-%d %H:%M'))
    L.append('')
    if WINDOWS:
        L += hardware_windows()
    elif MAC:
        L += hardware_mac()
    else:
        L += ['OS: ' + platform.platform(), 'Cores: %d logical' % (os.cpu_count() or 0)]
    try:
        d = shutil.disk_usage(ROOT)
        L.append('free disk (game folder\'s drive): %.1f of %.1f GB' % (d.free / 2 ** 30, d.total / 2 ** 30))
    except OSError:
        pass
    try:                                                    # the adapter the game really drew with
        with open(os.path.join(log_dir(), 'last_run_err.txt'), 'rb') as f:
            L += [ln for ln in decode(f.read(1024 * 1024)).splitlines() if ln.startswith('[gpu]')][:2]
    except OSError:
        pass
    ini = os.path.join(ROOT, 'launcher.ini')
    if os.path.isfile(ini):
        L += ['', 'launcher.ini:'] + ['  ' + ln for ln in read_capped(ini, 16384, 16384).splitlines()]
    s = settings_plist() if MAC else {}
    if s:                                   # chosen keys only: settings.plist also holds the disc key and image path
        L += ['', 'Unhollowed.app settings:']
        L += ['  %s=%s' % (k, s[k]) for k in ('fps60', 'movies', 'size', 'res', 'log', 'input', 'extra') if k in s]
    L += ['', 'environment when the report was made (PLAY.bat / play.sh set their own for the game):']
    L += env_lines(os.environ) or ['  (no DSR_ / LD_ / PS3_ variables)']
    return red.text('\n'.join(L) + '\n')


# ------------------------------------------------------------------------------------------------
# Crashes and recordings
# ------------------------------------------------------------------------------------------------
def windows_crash_records():
    """Windows' own record of the last week's crashes of the game. A crash Windows handles itself (heap corruption,
    a fast-fail) can end the game with nothing in its log; the Application event log has the code and module."""
    return ps("Get-WinEvent -FilterHashtable @{LogName='Application'; Id=1000,1002;"
              " StartTime=(Get-Date).AddDays(-7)} -ErrorAction SilentlyContinue | Where-Object {"
              " ($_.Properties | ForEach-Object { [string]$_.Value }) -match 'DarkSoulsRecomp' } |"
              " Select-Object -First 5 | ForEach-Object { '--- ' + $_.TimeCreated.ToString('s') + ' event ' + $_.Id;"
              " ($_.Properties | ForEach-Object { [string]$_.Value }) -join ' | ' }")


def crash_files(red):
    """(name in the zip, bytes) for dumps and crash text."""
    out, d = [], log_dir()
    for f in newest([os.path.join(d, 'crash*.dmp')], 2):
        if os.path.getsize(f) > DUMP_MAX:
            out.append(('crash/%s.txt' % os.path.basename(f), b'dump left out: too large\n'))
            continue
        with open(f, 'rb') as h:
            out.append(('crash/' + red.text(os.path.basename(f)), red.binary(h.read())))
    for f in newest([os.path.join(d, 'crash*.txt'), os.path.join(d, 'hang*.txt')], 4):
        out.append(('crash/' + red.text(os.path.basename(f)), red.text(read_capped(f)).encode('utf-8')))
    if MAC:
        reports = os.path.expanduser('~/Library/Logs/DiagnosticReports')
        for f in newest([os.path.join(reports, 'DarkSoulsRecomp*.ips'), os.path.join(reports, 'DarkSoulsRecomp*.crash')], 3):
            out.append(('crash/' + red.text(os.path.basename(f)), red.text(read_capped(f)).encode('utf-8')))
    if WINDOWS:
        ev = windows_crash_records()
        if ev:
            out.append(('crash/windows_events.txt', red.text(ev + '\n').encode('utf-8')))
    return out


def trim_perf(path):
    """A long recording: the info lines and the 90 s around each F8 mark, else its head and tail."""
    if os.path.getsize(path) <= PERF_MAX:
        return read_capped(path, PERF_MAX, 0)
    with open(path, 'rb') as f:
        lines = decode(f.read()).splitlines(True)
    timed = []
    for ln in lines:
        p = ln.split()
        try:
            timed.append((int(p[1]) if p[0] == '#' else int(p[0]), p[2:3], ln))
        except (ValueError, IndexError):
            pass
    win = [(t - 90000000, t + 90000000) for t, k, _ in timed if k == ['mark']]
    out = ''.join(ln for t, k, ln in timed if k == ['info'] or any(a <= t <= b for a, b in win))
    if win and len(out) <= PERF_MAX:
        return '[trimmed to 90 s around each F8 mark]\n' + out
    return read_capped(path, PERF_MAX // 4, PERF_MAX * 3 // 4)


def perf_files(red):
    out = []
    for perf in newest([os.path.join(ROOT, 'perf', '*', 'perf.txt')], 2):
        name = 'perf/' + red.text(os.path.basename(os.path.dirname(perf)))
        try:
            r = subprocess.run([sys.executable, os.path.join(ROOT, 'tools', 'perf_report.py'), perf],
                               capture_output=True, timeout=300, env=dict(os.environ, PYTHONUTF8='1'))
            report = decode(r.stdout + r.stderr)
        except (OSError, subprocess.SubprocessError) as e:
            report = 'perf_report.py did not finish: %s\n' % type(e).__name__
        out.append((name + '/report.txt', red.text(report).encode('utf-8')))
        out.append((name + '/perf.txt', red.text(trim_perf(perf)).encode('utf-8')))
    return out


# ------------------------------------------------------------------------------------------------
def build(red):
    """[(name in the zip, bytes)]"""
    files = [('system.txt', system_info(red).encode('utf-8'))]
    for f in log_files():
        try:
            files.append(('logs/' + os.path.basename(f), red.text(read_capped(f)).encode('utf-8')))
        except OSError:
            pass
    for part in (crash_files, perf_files):
        try:
            files += part(red)
        except OSError as e:
            files.append((part.__name__ + '_failed.txt', red.text(str(e)).encode('utf-8')))
    return files


def write_zip(out, files):
    with zipfile.ZipFile(out, 'w', zipfile.ZIP_DEFLATED, compresslevel=9) as z:
        for name, data in files:
            z.writestr(name, data)


def main():
    files = build(make_redactor())
    os.makedirs(log_dir(), exist_ok=True)
    out = os.path.join(log_dir(), 'report_%s.zip' % datetime.datetime.now().strftime('%Y%m%d_%H%M%S'))
    write_zip(out, files)
    if os.path.getsize(out) > ZIP_LIMIT:
        files = [(n, d) for n, d in files if not n.endswith('.dmp')]
        files.append(('crash/left_out.txt', b'crash dumps left out to fit the 25 MB limit\n'))
        write_zip(out, files)
    print('The report holds:')
    for name, data in files:
        print('  %-40s %7.0f KB' % (name, len(data) / 1024))
    if not any(n.startswith('logs/last_run') for n, _ in files):
        print('(No game log yet: if the problem is in the game, play once first and run this again.)')
    print()
    print('Attach this file to your GitHub issue (%s):' % ISSUES)
    print(out)
    if '--no-open' in sys.argv:
        return
    try:
        if WINDOWS:
            subprocess.run(['explorer', '/select,', out])
            os.startfile(ISSUES)
        elif MAC:
            subprocess.run(['open', '-R', out])
            subprocess.run(['open', ISSUES])
    except OSError:
        pass


if __name__ == '__main__':
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(errors='replace')
        except (AttributeError, ValueError):
            pass
    main()
