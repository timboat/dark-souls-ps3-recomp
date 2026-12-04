/*
 * win_frame_clock.h -- the Windows frame clock.
 *
 * The port's frame clock has to pace the game at a true 60 Hz and still give
 * the renderer a chance to drain its work between frames. The Mac build does
 * this with a nanosecond clock and a condition variable; on Windows the
 * equivalent is the performance counter and a high-resolution waitable timer.
 *
 * Two properties matter and are easy to get wrong:
 *
 *   - The tick period is 1/60 s, which is 16.666... ms. An integer 16 ms
 *     step accumulates 0.4 ms of error per frame, so the game runs 4 % fast
 *     and the pacing drifts visibly against a 60 Hz display. The tick is
 *     therefore accumulated in exact rational ticks: qpf/60 with the
 *     remainder carried to the next tick, so the period is exactly right
 *     however long the clock runs.
 *
 *   - The wait between frames is not the frame period. The renderer's work
 *     has to be drained in small pieces, or a multi-pass render fence
 *     stretches a frame that should have taken 16 ms into 33 ms. So the wait
 *     is 2 ms and the frame's work is done between two waits.
 *
 * The three rules the frame loop must keep (they are the port's, and they are
 * not this file's to change):
 *
 *   Rule 1  The tick count follows the wall clock. A window that was
 *           minimized or occluded must not produce a burst of catch-up
 *           frames afterwards, so the number of ticks that may fire in one
 *           go is capped (240, four seconds' worth).
 *   Rule 2  A frame that is ready to be shown is shown BEFORE the command
 *           fifo is drained. Draining first can let the guest write the next
 *           frame over the one that was about to be presented.
 *   Rule 3  The fifo is drained on every wake, not only on a frame tick.
 *
 * Rule 1 is enforced here (the cap); rules 2 and 3 live in the frame loop.
 */
#ifndef UNHOLLOWED_WIN_FRAME_CLOCK_H
#define UNHOLLOWED_WIN_FRAME_CLOCK_H

#if defined(_WIN32)

#include <windows.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* The target frame rate. */
#define WIN_FRAME_CLOCK_HZ 60

/* The most ticks that may fire at once after the process was starved. Four
 * seconds' worth: past that the game is behind by more than a frame of real
 * time and catching up would only make it later. */
#define WIN_FRAME_CLOCK_MAX_CATCHUP 240

/* The sub-frame wake interval, in milliseconds. */
#define WIN_FRAME_CLOCK_SUBFRAME_MS 2

typedef struct win_frame_clock {
    /* The performance counter's frequency: ticks per second. */
    LARGE_INTEGER qpf;

    /* The QPC reading the next frame is due at. */
    LARGE_INTEGER next_tick;

    /* The fractional accumulator: ticks owed so far, and the denominator
     * (the frame rate). The remainder is carried into the next tick, so the
     * period is exact. */
    int64_t accum_remainder;

    /* The high-resolution waitable timer, or NULL when the system does not
     * have one (Windows before 10 1803). */
    HANDLE timer;

    /* How many ticks fired in the current wake. */
    uint32_t fired;

    /* Set once the clock has been started. */
    int running;

    /* Set when the high-resolution timer is unavailable and the clock falls
     * back to timeBeginPeriod(1) + Sleep(1). */
    int fallback_timer;
} win_frame_clock;

/* Prepares the clock. Returns 0 on success. A clock that cannot be prepared
 * is not fatal: the caller can fall back to the old Sleep-based pacing. */
int win_frame_clock_init(win_frame_clock* clk);

/* Releases the timer and undoes the timer-resolution change, if it was made. */
void win_frame_clock_destroy(win_frame_clock* clk);

/* Starts (or restarts) the tick sequence. */
void win_frame_clock_start(win_frame_clock* clk);

/* Stops the tick sequence. The deadline is kept. */
void win_frame_clock_stop(win_frame_clock* clk);

/* The QPC reading the next frame is due at. */
LARGE_INTEGER win_frame_clock_next_deadline(const win_frame_clock* clk);

/* Waits for the next wake (about 2 ms) and reports whether a frame tick came
 * due in it. Returns 0 if the clock is not running.
 *
 * The wait is bounded by the next frame deadline, so a tick is never late
 * because the sleep was too long. */
int win_frame_clock_wait_for_wakeup(win_frame_clock* clk, int* out_tick_fired);

#ifdef __cplusplus
}
#endif

#endif /* _WIN32 */
#endif /* UNHOLLOWED_WIN_FRAME_CLOCK_H */
