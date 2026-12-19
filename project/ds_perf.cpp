// ds_perf.cpp -- the game side of the hitch recorder (PLAY.bat records every run; tools/perf_report.py reads it).
// Ported from the Demon's Souls port's step hook (its NOTES fixes 46, 57-59). tools/patch_lifted_perf.py calls
// ds_perf_step() once per game step from func_001423A0, right after the step's frame time is read into f31.
//
// With DES_PERF=1 every step adds to the perf log (LD_PRESENT_LOG, rsx_live_draw.c), on its microsecond clock:
//   # <us> step <step s> <right stick x> <y> <pad: 0 none, 1 pad, 2 keyboard+mouse> <host pad polls>
//          <mouse dx> <dy> <CPU us this thread used since the previous step>
//   # <us> mark <n>            F8 in the game window: the player saw a hitch just now (the window title counts them)
//   # <us> info <VAR>=<value>  the settings the run was made with, once
// and ps3_perf_step_begin() arms the late-step stack sampler (DES_PERF_STACKS=1): when a step runs
// DES_PERF_STACK_MS (default 28) ms, the main thread, HighGraphics and the renderer are sampled.
// Windows only for now: the perf log lives in the D3D12 renderer (the other hosts' stubs do nothing).
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>

#if defined(_WIN32)
extern "C" {
void ps3_perf_note(const char* fmt, ...);
void ps3_perf_step_begin(void);
unsigned long long ps3_thread_cpu_us(void);
int ps3_host_pad_debug(int* rx, int* ry, int* polls, int* mdx, int* mdy);
int ps3_host_hotkey(int vk);
void ps3_host_title_suffix(const char* s);

void ds_perf_step(double dt)
{
    static int on = -1;
    if (on < 0) {
        const char* e = getenv("DES_PERF");
        on = (e && *e == '1') ? 1 : 0;
        if (on) {
            ps3_host_title_suffix(" | recording: F8 marks a hitch");
            fprintf(stderr, "[ds-perf] recording on (F8 marks a hitch)\n");
            const char* v[] = { "DSR_60FPS", "DSR_UNCAPPED", "DSR_EDGE_WORKERS", "LD_RES_SCALE", "LD_GPU_WARM",
                                "PS3_WINDOW_MODE", "PS3_INPUT_MODE", "DSR_MOVIES", "LD_FILTER", "DS_SPU_RZ_ONLY" };
            char info[600]; info[0] = 0;
            for (unsigned i = 0; i < sizeof v / sizeof v[0]; i++) {
                const char* x = getenv(v[i]);
                snprintf(info + strlen(info), sizeof info - strlen(info), " %s=%s", v[i], x && *x ? x : "-");
            }
            ps3_perf_note("info%s", info);
        }
    }
    if (!on) return;
    ps3_perf_step_begin();
    int rx, ry, polls, mdx, mdy;
    const int src = ps3_host_pad_debug(&rx, &ry, &polls, &mdx, &mdy);
    static unsigned long long cpu_last;
    const unsigned long long cpu = ps3_thread_cpu_us();
    ps3_perf_note("step %.5f %d %d %d %d %d %d %llu", dt, rx, ry, src, polls, mdx, mdy,
                  cpu_last ? cpu - cpu_last : 0ull);
    cpu_last = cpu;
    if (ps3_host_hotkey(0x77 /* VK_F8 */)) {
        static int marks;
        marks++;
        ps3_perf_note("mark %d", marks);
        char t[96];
        snprintf(t, sizeof t, " | recording: %d hitch%s marked (F8)", marks, marks == 1 ? "" : "es");
        ps3_host_title_suffix(t);
        fprintf(stderr, "[ds-perf] mark %d (F8)\n", marks);
    }
}
}
#else
extern "C" void ds_perf_step(double dt) { (void)dt; }   // the perf log is D3D12-only
#endif
