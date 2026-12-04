/*
 * win_frame_clock.cpp -- the Windows frame clock. See win_frame_clock.h.
 */
#if defined(_WIN32)

#include "win_frame_clock.h"

#include <mmsystem.h>

/* CREATE_WAITABLE_TIMER_HIGH_RESOLUTION arrived in Windows 10 1803. An older
 * system rejects the flag, and the call fails with ERROR_INVALID_PARAMETER;
 * that is the fallback path, not an error. */
#ifndef CREATE_WAITABLE_TIMER_HIGH_RESOLUTION
#define CREATE_WAITABLE_TIMER_HIGH_RESOLUTION 0x00000002
#endif

/* The 100 ns units a waitable timer counts in. */
#define WIN_FRAME_CLOCK_TIMER_UNITS_PER_MS 10000LL

int win_frame_clock_init(win_frame_clock* clk)
{
    if (!clk) return -1;

    ZeroMemory(clk, sizeof(*clk));

    if (!QueryPerformanceFrequency(&clk->qpf) || clk->qpf.QuadPart <= 0) {
        return -1;
    }

    /* The high-resolution timer: a 2 ms wake with a jitter of well under a
     * millisecond, which is what keeps the render-pass drain latency inside
     * the frame budget. */
    clk->timer = CreateWaitableTimerExW(NULL, NULL,
                                        CREATE_WAITABLE_TIMER_HIGH_RESOLUTION,
                                        TIMER_ALL_ACCESS);
    if (!clk->timer) {
        /* Older Windows: raise the timer resolution instead and sleep for a
         * millisecond. Coarser, but the clock still keeps exact ticks. */
        clk->fallback_timer = 1;
        timeBeginPeriod(1);
    }

    return 0;
}

void win_frame_clock_destroy(win_frame_clock* clk)
{
    if (!clk) return;

    win_frame_clock_stop(clk);

    if (clk->timer) {
        CancelWaitableTimer(clk->timer);
        CloseHandle(clk->timer);
        clk->timer = NULL;
    }
    if (clk->fallback_timer) {
        timeEndPeriod(1);
        clk->fallback_timer = 0;
    }
}

void win_frame_clock_start(win_frame_clock* clk)
{
    if (!clk) return;
    if (clk->running) return;

    QueryPerformanceCounter(&clk->next_tick);
    clk->accum_remainder = 0;
    clk->fired = 0;
    clk->running = 1;
}

void win_frame_clock_stop(win_frame_clock* clk)
{
    if (!clk) return;
    clk->running = 0;
}

LARGE_INTEGER win_frame_clock_next_deadline(const win_frame_clock* clk)
{
    LARGE_INTEGER zero;
    if (!clk) { zero.QuadPart = 0; return zero; }
    return clk->next_tick;
}

int win_frame_clock_wait_for_wakeup(win_frame_clock* clk, int* out_tick_fired)
{
    LARGE_INTEGER now;
    int64_t period_ticks;
    int64_t wait_ticks;

    if (out_tick_fired) *out_tick_fired = 0;
    if (!clk || !clk->running) return 0;

    /* The exact period of one frame, in QPC ticks: qpf/60 with the
     * remainder carried to the next tick. Carrying it is what makes the
     * period exact over time -- a plain qpf/60 would lose up to a tick of
     * the remainder every frame and run 4 % fast. */
    period_ticks = clk->qpf.QuadPart / WIN_FRAME_CLOCK_HZ;
    const int64_t remainder = clk->qpf.QuadPart % WIN_FRAME_CLOCK_HZ;

    /* How long until the next frame is due. */
    QueryPerformanceCounter(&now);
    int64_t until_tick = clk->next_tick.QuadPart - now.QuadPart;
    if (until_tick < 0) until_tick = 0;

    /* The sub-frame wake interval, but never past the next frame: a wake
     * that overshoots the deadline would make the frame late. */
    wait_ticks = clk->qpf.QuadPart * WIN_FRAME_CLOCK_SUBFRAME_MS / 1000;
    if (wait_ticks > until_tick) wait_ticks = until_tick;
    if (wait_ticks < 0) wait_ticks = 0;

    if (clk->timer) {
        /* A negative due time is relative, in 100 ns units. */
        LARGE_INTEGER dueTime;
        dueTime.QuadPart = -(wait_ticks * WIN_FRAME_CLOCK_TIMER_UNITS_PER_MS / clk->qpf.QuadPart);
        if (dueTime.QuadPart == 0) dueTime.QuadPart = -1;
        if (SetWaitableTimerEx(clk->timer, &dueTime, 0, NULL, NULL, NULL, 0)) {
            WaitForSingleObject(clk->timer, INFINITE);
        } else {
            Sleep(1);
        }
    } else {
        /* The fallback: a millisecond of sleep, which is what the raised
         * timer resolution makes accurate enough. */
        Sleep(1);
    }

    /* Now the tick count. Every whole period that has passed is a frame. */
    QueryPerformanceCounter(&now);
    clk->fired = 0;
    while (now.QuadPart >= clk->next_tick.QuadPart) {
        if (clk->fired >= WIN_FRAME_CLOCK_MAX_CATCHUP) {
            /* Rule 1: the process was starved (a minimized window, a long
             * load). The clock resynchronises with the wall clock instead of
             * firing a burst of catch-up frames. */
            clk->next_tick = now;
            clk->accum_remainder = 0;
            break;
        }
        /* One whole period now; the fractional remainder is paid below, one
         * QPC tick at a time, when the accumulator reaches 60. Adding the
         * remainder here as well would make the period qpf/60 + remainder
         * (40 ticks per frame at a 10 MHz QPF) and drift ~1.4 s per hour. */
        clk->next_tick.QuadPart += period_ticks;
        clk->accum_remainder += remainder;
        if (clk->accum_remainder >= WIN_FRAME_CLOCK_HZ) {
            clk->accum_remainder -= WIN_FRAME_CLOCK_HZ;
            clk->next_tick.QuadPart += 1;
        }
        clk->fired++;
    }

    if (out_tick_fired) *out_tick_fired = (clk->fired > 0);
    return 1;
}

#endif /* _WIN32 */
