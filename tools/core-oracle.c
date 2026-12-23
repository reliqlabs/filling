#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* Read the active state and reuse the midend's in-memory save callbacks. */
#include "midend.c"
#define encode_params filling_encode_params
#include "filling.c"
#undef encode_params

static void check(const char *error)
{
    if (error) fatal("%s", error);
}

static void json_string(const char *s)
{
    if (!s) {
        fputs("null", stdout);
        return;
    }
    putchar('"');
    for (; *s; s++) {
        unsigned char c = *s;
        if (c == '\n') fputs("\\n", stdout);
        else if (c < 32) printf("\\u%04x", c);
        else {
            if (c == '"' || c == '\\') putchar('\\');
            putchar(c);
        }
    }
    putchar('"');
}

static const char *boolean(bool value)
{
    return value ? "true" : "false";
}

static int number(const char *s, int limit)
{
    char *end;
    long n = strtol(s, &end, 10);
    if (end == s || *end || n < 0 || n >= limit) fatal("Invalid number: %s", s);
    return (int)n;
}

static void rng(const char *seed, int count)
{
    static const unsigned long limits[] = {1, 3, 10, 17, 100, 257, 65537, 134217729};
    random_state *rs = random_new(seed, strlen(seed));
    unsigned long *upto = snewn(count, unsigned long);
    int order[100];
    printf("{\"sequence\":\"For i=0..count-1: bits(i%%31+1), then "
           "upto([1,3,10,17,100,257,65537,134217729][i%%8]); then shuffle 0..99\","
           "\"count\":%d,\"seed\":", count);
    json_string(seed);
    printf(",\"bits\":[");
    for (int i = 0; i < count; i++) {
        printf("%s%lu", i ? "," : "", random_bits(rs, i % 31 + 1));
        upto[i] = random_upto(rs, limits[i % lenof(limits)]);
    }
    printf("],\"upto\":[");
    for (int i = 0; i < count; i++) printf("%s%lu", i ? "," : "", upto[i]);
    sfree(upto);
    for (int i = 0; i < 100; i++) order[i] = i;
    shuffle(order, 100, sizeof(*order), rs);
    printf("],\"shuffle\":[");
    for (int i = 0; i < 100; i++) printf("%s%d", i ? "," : "", order[i]);
    puts("]}");
    random_free(rs);
}

static void start(midend *me, const char *id)
{
    int w = INT_MAX, h = INT_MAX;
    if (!strpbrk(id, ":#")) fatal("Expected params#seed or params:desc");
    check(midend_game_id(me, id));
    midend_new_game(me);
    midend_size(me, &w, &h, false, 1);
}

static game_state *current(midend *me)
{
    return me->states[me->statepos - 1].state;
}

static void generate(midend *me, const char *params, const char *seed)
{
    char *id = snewn(strlen(params) + strlen(seed) + 2, char), *solution;
    sprintf(id, "%s#%s", params, seed);
    start(me, id);
    if (!solver(current(me)->board, me->params->w, me->params->h, &solution))
        fatal("Solver failed for %s", id);
    printf("{\"params\":");
    json_string(params);
    printf(",\"seed\":");
    json_string(seed);
    printf(",\"desc\":");
    json_string(me->desc);
    printf(",\"solution\":");
    json_string(solution + 1);
    puts("}");
    sfree(solution);
    sfree(id);
}

static void digits(const int *cells, int n)
{
    putchar('"');
    for (int i = 0; i < n; i++) putchar('0' + cells[i]);
    putchar('"');
}

static void snapshot(midend *me, const char *cmd)
{
    game_state *state = current(me);
    int n = me->params->w * me->params->h;
    char *id = midend_get_game_id(me), *seed = midend_get_random_seed(me);
    struct midend_serialise_buf save = {0};
    game_drawstate *ds = game_new_drawstate(me->drawing, state);
    draw_grid(me->drawing, ds, state, NULL, false, true, true);
    printf("{\"cmd\":");
    json_string(cmd);
    printf(",\"board\":");
    digits(state->board, n);
    printf(",\"clues\":");
    digits(state->shared->clues, n);
    printf(",\"states\":\"");
    for (int i = 0; i < n; i++) {
        int flags = ds->flags[i];
        putchar(flags & CORRECT_BG ? 'C' : flags & ERROR_BG ? 'E' : '.');
    }
    printf("\",\"walls\":\"");
    for (int i = 0; i < n; i++) {
        int flags = ds->flags[i];
        putchar('0' + !!(flags & BORDER_R) + 2 * !!(flags & BORDER_D));
    }
    game_free_drawstate(me->drawing, ds);
    printf("\",\"completed\":%s,\"can_undo\":%s,\"can_redo\":%s,\"game_id\":",
           boolean(midend_status(me) > 0), boolean(midend_can_undo(me)),
           boolean(midend_can_redo(me)));
    json_string(id);
    printf(",\"seed_id\":");
    json_string(seed);
    printf(",\"save\":");
    midend_serialise(me, midend_serialise_buf_write, &save);
    midend_serialise_buf_write(&save, "", 1);
    json_string(save.buf);
    puts("}");
    sfree(save.buf);
    sfree(seed);
    sfree(id);
}

static void input(midend *me, char *cells, const char *arg, bool hint)
{
    int w = me->params->w, n = w * me->params->h, tile = me->tilesize;
    int x = 0, y = 0, button = LEFT_BUTTON;
    if (hint && !strcmp(cells, "-")) {
        /* A click in the margin clears stale selections and hides the cursor. */
        midend_process_key(me, 0, 0, LEFT_BUTTON);
    } else {
        while (cells) {
            int i = number(strsep(&cells, ","), n);
            x = (i % w + 1) * tile;
            y = (i / w + 1) * tile;
            midend_process_key(me, x, y, button);
            button = LEFT_DRAG;
        }
    }
    midend_process_key(me, x, y, LEFT_RELEASE);
    if (hint && strcmp(arg, "-")) {
        int i = number(arg, n);
        me->ui->cur_x = i % w;
        me->ui->cur_y = i / w;
        midend_process_key(me, 0, 0, CURSOR_SELECT);
    }
    int key = hint ? 'h' : '0' + number(arg, 10);
    midend_process_key(me, 0, 0, key == '0' ? '\b' : key);
}

static void command(midend *me, char *cmd)
{
    if (!strncmp(cmd, "id ", 3)) {
        start(me, cmd + 3);
        return;
    }
    if (!me->statepos) fatal("Expected id before %s", cmd);
    if (!strncmp(cmd, "set ", 4) || !strncmp(cmd, "hint ", 5)) {
        bool hint = *cmd == 'h';
        char *arg = cmd + (hint ? 5 : 4);
        char *cells = strsep(&arg, " ");
        if (!arg) fatal("Expected two arguments for %s", cmd);
        input(me, cells, arg, hint);
    } else if (!strcmp(cmd, "solve")) check(midend_solve(me));
    else if (!strcmp(cmd, "new")) midend_process_key(me, 0, 0, UI_NEWGAME);
    else if (!strcmp(cmd, "undo")) midend_process_key(me, 0, 0, UI_UNDO);
    else if (!strcmp(cmd, "redo")) midend_process_key(me, 0, 0, UI_REDO);
    else if (!strcmp(cmd, "restart")) midend_restart_game(me);
    else if (!strcmp(cmd, "clear-history")) midend_clear_newgame_history(me);
    else if (!strcmp(cmd, "reload")) {
        struct midend_serialise_buf save = {0};
        midend_serialise(me, midend_serialise_buf_write, &save);
        struct midend_serialise_buf_read_ctx reader = {&save, save.len, 0};
        check(midend_deserialise(me, midend_serialise_buf_read, &reader));
        sfree(save.buf);
    } else fatal("Unknown command: %s", cmd);
}

static void trace(midend *me, FILE *file)
{
    char *line = NULL;
    size_t cap = 0;
    while (getline(&line, &cap, file) >= 0) {
        line[strcspn(line, "\r\n")] = 0;
        if (!*line) continue;
        char *cmd = dupstr(line);
        command(me, cmd);
        snapshot(me, line);
        sfree(cmd);
    }
    if (ferror(file)) fatal("Cannot read trace");
    free(line);
}

static bool read_save(void *file, void *buf, int len)
{
    return fread(buf, 1, len, file) == (size_t)len;
}

static void check_save(midend *me, FILE *file, const char *path)
{
    const char *error = midend_deserialise(me, read_save, file);
    const char *base = strrchr(path, '/');
    printf("{\"file\":");
    json_string(base ? base + 1 : path);
    printf(",\"accepted\":%s,\"message\":", boolean(!error));
    json_string(error);
    if (!error) {
        printf(",\"board\":");
        digits(current(me)->board, me->params->w * me->params->h);
    }
    puts("}");
}

int main(int argc, char **argv)
{
    static const drawing_api api = {1, NULL};
    if (argc == 4 && !strcmp(argv[1], "rng")) {
        rng(argv[2], number(argv[3], INT_MAX));
        return 0;
    }
    /* nullfe.c seeds the midend with a single zero byte, including for UI_NEWGAME. */
    midend *me = midend_new(NULL, &thegame, &api, NULL);
    if (argc == 4 && !strcmp(argv[1], "generate")) {
        generate(me, argv[2], argv[3]);
    } else if (argc == 3 && (!strcmp(argv[1], "trace") || !strcmp(argv[1], "check-save"))) {
        FILE *file = fopen(argv[2], "rb");
        if (!file) fatal("Cannot open %s", argv[2]);
        if (!strcmp(argv[1], "trace")) trace(me, file);
        else check_save(me, file, argv[2]);
        fclose(file);
    } else fatal("Expected rng SEED COUNT, generate PARAMS SEED, trace FILE or check-save FILE");
    midend_free(me);
    return 0;
}
