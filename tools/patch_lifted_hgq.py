#!/usr/bin/env python3
"""Re-check the HighGraphics task queue after a blocking wait (Dark Souls BLUS30782 v1.00).

The queue (a lwmutex at obj+0x30 + 8, a manual-reset "not empty" event at obj+0x58, a list sentinel at obj+0x8C
whose +4 is the head) has two consumers: the HighGraphics side pops with r4 = 1 (blocking, func_00EEBB68) and the
"HG_Watchdog" worker peeks and pops with r4 = 0 (func_00EEBD20). The blocking forms (pop func_00D4C74C, peek
func_00D4C644) wait on the event when the list is empty, relock, and then take the head WITHOUT looking again:

    blocking consumer waits on the empty list
    producer pushes a task, sets the event
    the worker's non-blocking pop takes the lock first, takes that task, sees the list empty, resets the event
    the woken blocking consumer relocks and "takes" the head of the empty list: the sentinel, as a task
    (sentinel - 0x24), and the queue's links are garbage from then on

A PS3 rarely interleaves that way; a PC with every thread on its own core does: on the warp tour (Blighttown and
the Burg, then the Demon Ruins start) the game stopped ~35 s into Izalith in 3 of 7 runs -- a NULL head popped by
the worker (r3 = 0xFFFFFFDC = NULL - 0x24), HighGraphics calling through zeroed objects, the game's assert
(docs/WINDOWS.md). Here, after the relock, an empty list goes back to the wait instead (r3 = obj+0x30, the
state the wait path starts from), which only changes the case that corrupted the queue. "[hgq]" counts the
re-waits on stderr. Idempotent.

    python tools/patch_lifted_hgq.py port/recompiled
"""
import sys
from pathlib import Path

MARK = "/* patch_lifted_hgq */"
SITES = [  # (the relock + goto after the wait, the wait path's label, which function)
    ("0x00D4C874", "loc_00D4C7B0", "loc_00D4C840", "pop"),
    ("0x00D4C718", "loc_00D4C6A8", "loc_00D4C6E4", "peek"),
]
DECL = 'extern "C" void ds_hgq_rewait(const char* what, uint32_t obj, uint32_t tid);\n'
HELPER = (
    '#include <atomic>\n'
    'extern "C" void ds_hgq_rewait(const char* what, uint32_t obj, uint32_t tid) { ' + MARK + '\n'
    '    static std::atomic<int> n{0};\n'
    '    const int k = ++n;\n'
    '    if (k <= 20 || (k & (k - 1)) == 0)\n'
    '        fprintf(stderr, "[hgq] %s woke to an empty queue (obj 0x%08X, tid %u): waiting again (#%d)\\n", what, obj, tid, k);\n'
    '}\n')


def main() -> int:
    root = Path(sys.argv[1] if len(sys.argv) > 1 else "port/recompiled")
    files = sorted(root.glob("ppu_recomp_*.cpp"))
    done = 0
    for f in files:
        text = f.read_text()
        if "void func_00D4C74C(" not in text:
            continue
        if MARK in text:
            print(f"patch_lifted_hgq: {f.name} already patched")
            return 0
        for lr, label, wait_label, what in SITES:
            old = (f"        ctx->lr = {lr}; func_00C87C84(ctx); DRAIN_TRAMPOLINE(ctx);\n"
                   "        /* nop */;\n"
                   "        ctx->gpr[10] = vm_read32(ctx->gpr[31] + 0x0);\n"
                   f"        goto {label};\n")
            if text.count(old) != 1:
                print(f"patch_lifted_hgq: {what} site not found once in {f.name} -- a different lift?")
                return 1
            new = (f"        ctx->lr = {lr}; func_00C87C84(ctx); DRAIN_TRAMPOLINE(ctx);\n"
                   "        /* nop */;\n"
                   "        ctx->gpr[10] = vm_read32(ctx->gpr[31] + 0x0);\n"
                   f"        {{ const uint32_t s_ = (uint32_t)ctx->gpr[10] + 0x8C; {MARK}\n"
                   "          if (vm_read32(s_ + 0x4) == s_) {\n"
                   f"            ds_hgq_rewait(\"{what}\", (uint32_t)ctx->gpr[10], (uint32_t)ctx->thread_id);\n"
                   "            ctx->gpr[3] = (uint32_t)((uint32_t)ctx->gpr[10] + 0x30);\n"
                   f"            goto {wait_label};\n"
                   "          } }\n"
                   f"        goto {label};\n")
            text = text.replace(old, new)
        first = text.find("\nvoid ")
        text = text[:first + 1] + DECL + HELPER + text[first + 1:]
        f.write_text(text)
        done += 1
        print(f"patch_lifted_hgq: {f.name}: pop and peek re-check the queue after a wait")
    if not done:
        print("patch_lifted_hgq: func_00D4C74C not found")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
