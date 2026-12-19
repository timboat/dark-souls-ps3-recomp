#!/usr/bin/env python3
"""resolve_map.py -- name the addresses in a hang dump or a crash log.

The runtime's watchdog prints the raw return address of a thread it stopped
("ret rva=0x0001abcd"), and the crash handler prints the faulting address.
Neither is a symbol: without the linker map the log says only where in the
binary the program was, not what it was doing.

This reads the map file the linker wrote (DS_LINK_MAP=ON puts
DarkSoulsRecomp.map next to the exe) and resolves an address to the function
that contains it.

    python tools/resolve_map.py port/build-release/DarkSoulsRecomp.map 0x1abcd
    python tools/resolve_map.py port/build-release/DarkSoulsRecomp.map 0x1abcd 0x2ef00

An address may be given as an RVA (the map's own addresses) or as an absolute
address (a crash dump's); the map's preferred image base is subtracted from
an absolute one automatically.

A linker map has two listings that look alike and must not be confused:

    the section map         0001:00000000  0001abc0  00000052  .text
    the public symbols      0001:00000140       f  func_00C3B810

The section map gives each section's address (so a symbol's offset inside a
section can be turned into an RVA); the public symbols are the names. The
section map has two numbers after the address, the symbol list has one
letter (the type) and the name.
"""
import argparse
import re
import sys

# "Preferred load address is 140000000"
_IMAGE_BASE = re.compile(r'Preferred load address is\s+([0-9A-Fa-f]+)', re.I)

# A section: "0001:00000000  0001abc0  00000052  .text"
#   group 1: the section number
#   group 2: the section's own address (its RVA)
_SECTION = re.compile(r'^\s*([0-9A-Fa-f]{4}):([0-9A-Fa-f]{8})\s+([0-9A-Fa-f]+)\s+([0-9A-Fa-f]+)\s+(\S+)\s*$')

# A public symbol: "0001:00000140       f  func_00C3B810"
#   group 1: the section number
#   group 2: the offset inside the section
#   group 3: the type, exactly one letter
#   group 4: the name
_SYMBOL = re.compile(r'^\s*([0-9A-Fa-f]{4}):([0-9A-Fa-f]{8})\s+(\S)\s+(\S+)\s*$')

# The other spelling some linkers use: "0001:00000140       ? = func_00C3B810"
_SYMBOL_EQ = re.compile(r'^\s*([0-9A-Fa-f]{4}):([0-9A-Fa-f]{8})\s+\S\s+=\s+(\S+)\s*$')


_SYMBOL_VA = re.compile(r'^\s*[0-9A-Fa-f]{4}:[0-9A-Fa-f]{8}\s+(\S+)\s+([0-9A-Fa-f]{16})\s+\S')


def parse_map(path):
    """(image_base, [(rva, name)]) from a linker map."""
    base = 0
    section_addr = {}      # section number -> its RVA
    symbols = []           # (rva, name)

    with open(path, 'r', encoding='utf-8', errors='replace') as f:
        for line in f:
            m = _IMAGE_BASE.search(line)
            if m:
                base = int(m.group(1), 16)
                continue

            # lld-link's (and link.exe's "Publics by Value") layout: the name, then its
            # absolute address, then the object: "0001:080f7900  ?func_00C35E88@@YAX... 00000001480f8900  ppu_recomp_032.cpp.obj"
            m = _SYMBOL_VA.match(line)
            if m:
                name = m.group(1)
                if name.startswith('?') and not name.startswith('??_'):
                    name = name[1:].split('@', 1)[0]
                symbols.append((int(m.group(2), 16) - (base or 0x140000000), name))
                continue

            # The section map comes first; the symbol list after it. They are
            # told apart by their shape, not by their position.
            m = _SYMBOL_EQ.match(line)
            if m:
                sec, off, name = m.group(1), int(m.group(2), 16), m.group(3)
                symbols.append((section_addr.get(sec, 0) + off, name))
                continue

            m = _SYMBOL.match(line)
            if m:
                sec, off, name = m.group(1), int(m.group(2), 16), m.group(4)
                symbols.append((section_addr.get(sec, 0) + off, name))
                continue

            m = _SECTION.match(line)
            if m:
                sec, addr = m.group(1), int(m.group(2), 16)
                if sec not in section_addr:
                    section_addr[sec] = addr

    symbols.sort(key=lambda t: t[0])
    return base, symbols


def resolve(base, symbols, addr):
    """The symbol whose range contains the address, or None."""
    # An address at or above the image base is absolute: make it an RVA.
    rva = addr - base if (base and addr >= base) else addr

    best = None
    for start, name in symbols:
        if start <= rva:
            best = (start, name)
        else:
            break
    return best


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    ap.add_argument('map', help='the .map file the linker wrote')
    ap.add_argument('addresses', nargs='+', help='addresses or RVAs, in hex (0x...) or decimal')
    ap.add_argument('--base', type=lambda s: int(s, 0), default=None,
                    help='the image base, if it is not in the map file')
    a = ap.parse_args(argv)

    try:
        base, symbols = parse_map(a.map)
    except OSError as e:
        print('error: cannot read %s (%s)' % (a.map, e), file=sys.stderr)
        return 1

    if a.base is not None:
        base = a.base
    if not symbols:
        print('warning: no symbols found in %s' % a.map, file=sys.stderr)

    for text in a.addresses:
        try:
            addr = int(text, 0)
        except ValueError:
            try:
                addr = int(text, 16)
            except ValueError:
                print('%s ?  (not an address)' % text)
                continue
        hit = resolve(base, symbols, addr)
        if hit:
            print('%s %s  (rva 0x%X)' % (text, hit[1], hit[0]))
        else:
            print('%s ?' % text)
    return 0


if __name__ == '__main__':
    sys.exit(main())
