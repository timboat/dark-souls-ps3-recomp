/*
 * win_cpu_guard.c -- pre-main CPU feature check for the Windows build.
 * (Contributed in PR #2 by huanghuangdaquan-beep.)
 *
 * An AVX2 build of the lifted SPU code runs AVX2 instructions in the first
 * microsecond of the process. On a CPU without AVX2 that is an
 * STATUS_ILLEGAL_INSTRUCTION (0xC000001D) inside the CRT, before main() runs
 * and before any diagnostic of ours can be printed: the user sees a process
 * that dies instantly with no explanation. (Windows used to be the only
 * platform with this problem; macOS is arm64 and never had it.)
 *
 * The check therefore has to run before anything else: a C constructor, which
 * the CRT runs from its .CRT$XCU table before main(). This file
 * is the one translation unit that must be compiled WITHOUT -mavx2, or the
 * guard itself would fault on the machine it exists to protect. CMake gives
 * it -mno-avx;-mno-avx2;-mno-fma explicitly (/arch:SSE2 is invalid on x86-64);
 * see project/CMakeLists.txt.
 *
 * The check is compiled in only for an AVX2 build. A non-AVX2 build (the
 * win-release-sse41 preset) compiles this file to nothing at all, so the
 * SSE4.1 baseline it targets keeps working on pre-Haswell CPUs.
 *
 * Exit code 78 is EX_CONFIG from sysexits.h: "configuration error". The
 * launcher looks for it and offers the matching build instead of showing a
 * crash.
 */

#if defined(_WIN32)

#include <windows.h>
#include <intrin.h>     /* __cpuid, __cpuidex */
#include <stdio.h>      /* snprintf */
#include <string.h>     /* memcpy */

#if defined(DS_REQUIRE_AVX2)

/* The exit code the launcher recognises. EX_CONFIG, from sysexits.h. */
#define WIN_CPU_GUARD_EXIT_EX_CONFIG 78

/* Names as the user should see them, in the order they are reported. */
static const char* k_feature_names[] = {
    "SSE4.1",
    "FMA",
    "AVX2",
    "AVX-512",
};

#if defined(DS_REQUIRE_AVX512)
#include <immintrin.h>
/* XGETBV is only reached after CPUID reported OSXSAVE; the target attribute lets clang emit it in this -mno-avx file */
__attribute__((target("xsave"))) static unsigned long long xcr0(void) { return _xgetbv(0); }
#define _xgetbv(n) xcr0()
#endif

static int missing_feature_mask(void)
{
    int regs[4];
    int missing = 0;

    /* Leaf 1: ECX bit 19 = SSE4.1, bit 12 = FMA. */
    __cpuid(regs, 1);
    const int ecx = regs[2];
    if (!(ecx & (1 << 19))) missing |= 1;   /* SSE4.1 */
    if (!(ecx & (1 << 12))) missing |= 1 << 1; /* FMA   */

    /* Leaf 7, subleaf 0: EBX bit 5 = AVX2. Needs the max leaf to be >= 7. */
    __cpuid(regs, 0);
    const int max_leaf = regs[0];
    if (max_leaf >= 7) {
        __cpuidex(regs, 7, 0);
        if (!(regs[1] & (1 << 5))) missing |= 1 << 2;   /* AVX2 */
#if defined(DS_REQUIRE_AVX512)
        /* DS_SPU_AVX512 build (setup picks it on a CPU that has it): EBX bits 16 F, 17 DQ, 30 BW, 31 VL, and the OS
         * must save the opmask and ZMM state (XCR0 bits 1-2 and 5-7, with OSXSAVE = leaf 1 ECX bit 27). */
        const unsigned need = (1u << 16) | (1u << 17) | (1u << 30) | (1u << 31);
        if (((unsigned)regs[1] & need) != need || !(ecx & (1 << 27)) || (_xgetbv(0) & 0xE6) != 0xE6)
            missing |= 1 << 3;
#endif
    } else {
        missing |= 1 << 2;
#if defined(DS_REQUIRE_AVX512)
        missing |= 1 << 3;
#endif
    }

    return missing;
}

static void report_and_exit(int missing)
{
    char message[512];
    size_t off = 0;
    int i;

    message[0] = '\0';
    for (i = 0; i < 4; ++i) {
        if (!(missing & (1 << i))) continue;
        const int n = lstrlenA(k_feature_names[i]);
        if ((size_t)n + 2 >= sizeof message - off) break;
        if (off) {
            message[off++] = ',';
            message[off++] = ' ';
        }
        memcpy(message + off, k_feature_names[i], (size_t)n);
        off += (size_t)n;
    }
    message[off] = '\0';

    char text[512];
    if (missing == (1 << 3))   /* only AVX-512: a build made on another, newer PC */
        snprintf(text, sizeof text,
                 "This copy of Dark Souls was built for a CPU with %s,\n"
                 "and this computer does not have it.\n\n"
                 "Run SETUP.bat again on this computer: it builds for the CPU\n"
                 "it runs on (or rebuild with -DDS_SPU_AVX512=OFF).",
                 message);
    else
        snprintf(text, sizeof text,
                 "This copy of Dark Souls was built for a CPU with %s,\n"
                 "and this computer does not have it.\n\n"
                 "Rebuild without AVX2 (the win-release-sse41 preset,\n"
                 "-DDS_AVX2=OFF) and run that build instead.",
                 message);
    MessageBoxA(NULL, text, "Unhollowed - CPU too old", MB_OK | MB_ICONERROR);

    /* Tell the launcher which instruction set was missing, so it can offer the
     * right rebuild instead of a generic failure. */
    char code[32];
    snprintf(code, sizeof code, "%d", missing);
    SetEnvironmentVariableA("UNHOLLOWED_MISSING_CPU_FEATURES", code);

    ExitProcess((UINT)WIN_CPU_GUARD_EXIT_EX_CONFIG);
}

/*
 * The loader runs the .CRT$XCU initializers before the entry point. A
 * constructor attribute puts this function in that section for the MSVC and
 * clang-cl C front ends.
 */
__attribute__((constructor))
static void win_cpu_guard_init(void)
{
    const int missing = missing_feature_mask();
    if (missing) report_and_exit(missing);
}

#else /* !DS_REQUIRE_AVX2 */

/* A non-AVX2 build has nothing to guard: the code it runs is the SSE4.1
 * baseline, which the plan lists as the minimum CPU requirement. The file is
 * still compiled (so the build does not change shape between presets), but it
 * contributes no code and no entry in .CRT$XCU. */
int win_cpu_guard_is_present(void) { return 0; }

#endif /* DS_REQUIRE_AVX2 */

#endif /* _WIN32 */
