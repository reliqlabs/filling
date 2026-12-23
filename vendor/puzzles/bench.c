/*
 * bench.c: time new_game_desc for one puzzle at given params.
 * usage: bench <paramstring> <count> [seedbase] [--verify] [--quiet] [--hist]
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include "puzzles.h"

extern const game thegame;

static double now(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec + 1e-9 * ts.tv_nsec;
}

static long hist[12], hist_boards, clue_cells, total_cells;

/*
 * Check that a fully filled grid is a legal Filling solution: every
 * orthogonally connected region of equal digits has area equal to
 * that digit. Also accumulate a region-size histogram.
 */
static bool validate_solution(const int *grid, int w, int h)
{
    int sz = w * h, i, *seen = snewn(sz, int), *stack = snewn(sz, int);
    bool ok = true;

    for (i = 0; i < sz; i++) seen[i] = 0;

    for (i = 0; i < sz; i++) {
        int n = grid[i], top = 0, area = 0;
        if (seen[i]) continue;
        if (n < 1 || n > 9) { ok = false; break; }
        stack[top++] = i;
        seen[i] = 1;
        while (top > 0) {
            int j = stack[--top], x = j % w, y = j / w, d;
            area++;
            for (d = 0; d < 4; d++) {
                static const int dx[4] = {-1, 1, 0, 0};
                static const int dy[4] = {0, 0, -1, 1};
                int nx = x + dx[d], ny = y + dy[d], k = ny * w + nx;
                if (nx < 0 || nx >= w || ny < 0 || ny >= h) continue;
                if (grid[k] != n || seen[k]) continue;
                seen[k] = 1;
                stack[top++] = k;
            }
        }
        if (area != n) { ok = false; break; }
        hist[n] += area;
    }
    hist_boards++;

    sfree(seen);
    sfree(stack);
    return ok;
}

int main(int argc, char **argv)
{
    const char *parstr = argc > 1 ? argv[1] : "13x9";
    int count = argc > 2 ? atoi(argv[2]) : 10;
    unsigned seedbase = argc > 3 ? (unsigned)atoi(argv[3]) : 0;
    bool verify = false, quiet = false, showhist = false;
    int i, k;
    double t0, t1, total = 0, worst = 0;
    double *times;
    game_params *params;

    for (k = 4; k < argc; k++) {
        if (!strcmp(argv[k], "--verify")) verify = true;
        if (!strcmp(argv[k], "--quiet")) quiet = true;
        if (!strcmp(argv[k], "--hist")) { showhist = true; verify = true; }
    }

    params = thegame.default_params();
    thegame.decode_params(params, parstr);

    times = snewn(count, double);

    for (i = 0; i < count; i++) {
        char seedbuf[64];
        int seedlen = sprintf(seedbuf, "%u", seedbase + (unsigned)i);
        random_state *rs = random_new(seedbuf, seedlen);
        char *aux = NULL, *desc;

        t0 = now();
        desc = thegame.new_desc(params, rs, &aux, false);
        t1 = now();
        times[i] = t1 - t0;
        total += times[i];
        if (times[i] > worst) worst = times[i];

        if (verify) {
            const char *err = thegame.validate_desc(params, desc);
            game_state *st;
            char *sol;
            const char *serr = NULL;
            int w = 0, h = 0, sz, j;
            int *grid;
            const char *p;

            if (err) { printf("INVALID %s: %s\n", desc, err); return 1; }
            st = thegame.new_game(NULL, params, desc);
            sol = thegame.solve(st, st, aux, &serr);
            if (!sol) { printf("UNSOLVABLE %s: %s\n", desc, serr); return 1; }

            /* parse params for dimensions */
            sscanf(parstr, "%dx%d", &w, &h);
            if (h == 0) h = w;
            sz = w * h;
            grid = snewn(sz, int);
            /* solve move is "s" followed by sz digits */
            for (j = 0, p = sol + 1; j < sz; j++)
                grid[j] = p[j] - '0';
            if (!validate_solution(grid, w, h)) {
                printf("BAD SOLUTION for %s: %s\n", desc, sol);
                return 1;
            }
            for (j = 0; j < sz; j++) total_cells++;
            for (p = desc; *p; p++)
                if (*p >= '1' && *p <= '9') clue_cells++;
            sfree(grid);
            sfree(sol);
            thegame.free_game(st);
        }
        if (!quiet) printf("%.6f %s\n", times[i], desc);
        sfree(desc);
        sfree(aux);
        random_free(rs);
    }

    for (i = 0; i < count; i++) {
        int j;
        for (j = i + 1; j < count; j++)
            if (times[j] < times[i]) {
                double t = times[i]; times[i] = times[j]; times[j] = t;
            }
    }
    fprintf(stderr, "%s n=%d total=%.3fs mean=%.4fs median=%.4fs "
            "p90=%.4fs max=%.4fs\n", parstr, count, total, total / count,
            times[count / 2], times[(count * 9) / 10], worst);
    if (showhist) {
        long tot = 0;
        for (i = 1; i <= 9; i++) tot += hist[i];
        fprintf(stderr, "  clue density %.1f%%; region size distribution "
                "(share of cells):\n   ", 100.0 * clue_cells / total_cells);
        for (i = 1; i <= 9; i++)
            fprintf(stderr, " %d:%.1f%%", i, tot ? 100.0 * hist[i] / tot : 0.0);
        fprintf(stderr, "\n");
    }

    sfree(times);
    thegame.free_params(params);
    return 0;
}
