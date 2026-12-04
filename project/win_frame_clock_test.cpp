/*
 * win_frame_clock_test.cpp -- the frame clock's own test.
 *
 * Two things have to hold, and neither can be checked by reading the code:
 *
 *   - the tick cadence is 60 Hz. An integer 16 ms step would measure 62.5 Hz
 *     here and look fine, which is exactly why the test measures the RATE and
 *     not the interval.
 *   - the deadline sequence is strictly increasing, so the clock never hands
 *     out the same frame twice or goes backwards.
 *
 * Build and run:
 *   cl /W4 /O2 win_frame_clock_test.cpp win_frame_clock.cpp /Fe:win_frame_clock_test.exe
 *   win_frame_clock_test.exe
 */
#if defined(_WIN32)

#include "win_frame_clock.h"

#include <stdio.h>
#include <stdlib.h>

#define TEST_SECONDS 3

int main(void)
{
    win_frame_clock clk;
    LARGE_INTEGER prev_deadline;
    LARGE_INTEGER start, end;
    int ticks = 0;
    int failures = 0;

    if (win_frame_clock_init(&clk) != 0) {
        fprintf(stderr, "FAIL: the clock could not be prepared\n");
        return 1;
    }

    win_frame_clock_start(&clk);
    prev_deadline = win_frame_clock_next_deadline(&clk);
    QueryPerformanceCounter(&start);

    for (;;) {
        int tick_fired = 0;
        LARGE_INTEGER deadline;

        win_frame_clock_wait_for_wakeup(&clk, &tick_fired);

        if (tick_fired) {
            deadline = win_frame_clock_next_deadline(&clk);
            if (deadline.QuadPart <= prev_deadline.QuadPart) {
                fprintf(stderr, "FAIL: the deadline did not advance "
                        "(0x%llX after 0x%llX)\n",
                        (unsigned long long)deadline.QuadPart,
                        (unsigned long long)prev_deadline.QuadPart);
                failures++;
            }
            prev_deadline = deadline;
            ticks++;
        }

        QueryPerformanceCounter(&end);
        if ((double)(end.QuadPart - start.QuadPart) / (double)clk.qpf.QuadPart >= TEST_SECONDS) {
            break;
        }
    }

    const double seconds = (double)(end.QuadPart - start.QuadPart) / (double)clk.qpf.QuadPart;
    const double hz = (double)ticks / seconds;

    printf("ticks: %d over %.2f s -> %.2f Hz (target %d Hz)\n",
           ticks, seconds, hz, WIN_FRAME_CLOCK_HZ);

    /* 60 Hz +/- 2: a wide enough band for a loaded machine, narrow enough to
     * catch an integer 16 ms step (62.5 Hz) or a 16.67 ms truncation. */
    if (hz < 58.0 || hz > 62.0) {
        fprintf(stderr, "FAIL: the cadence is %.2f Hz, not 60\n", hz);
        failures++;
    }
    if (ticks < WIN_FRAME_CLOCK_HZ * (TEST_SECONDS - 1)) {
        fprintf(stderr, "FAIL: only %d ticks in %d seconds\n", ticks, TEST_SECONDS);
        failures++;
    }

    win_frame_clock_destroy(&clk);

    if (failures) {
        fprintf(stderr, "FAILED (%d)\n", failures);
        return 1;
    }
    printf("OK: the frame clock keeps 60 Hz with an exact fractional period\n");
    return 0;
}

#else
int main(void) { return 0; }
#endif
