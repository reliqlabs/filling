/*
 * generator.c: make puzzle descriptions, for running in a Web Worker.
 *
 * The puzzle itself runs single-threaded in the page, so generating a
 * grid there freezes everything until it finishes. This is a second,
 * much smaller build of the same generator: the page asks it for a
 * puzzle of the size being played, it answers whenever it's done, and
 * the page has the next puzzle ready before the player asks for it.
 *
 * It links the game backend and the puzzle collection's core, with
 * nullfe.c standing in for a front end. Nothing here draws, solves for
 * display, or keeps any state between calls.
 */
#include <stdlib.h>
#include <string.h>

#include "puzzles.h"

extern const game thegame;

/*
 * Generate one puzzle description for the given parameter string, e.g.
 * "20x34". The seed comes from the caller so that each worker request
 * produces a different puzzle. Returns a malloced string, to be freed
 * with free_description(), or NULL if the parameters are unusable.
 */
char *generate_description(const char *params_string,
                           const char *seed, int seedlen)
{
    game_params *params;
    random_state *rs;
    char *aux = NULL, *desc;
    const char *error;

    params = thegame.default_params();
    thegame.decode_params(params, params_string);

    error = thegame.validate_params(params, true);
    if (error != NULL) {
        thegame.free_params(params);
        return NULL;
    }

    rs = random_new(seed, seedlen);
    desc = thegame.new_desc(params, rs, &aux, false);
    random_free(rs);
    sfree(aux);
    thegame.free_params(params);

    return desc;
}

void free_description(char *desc)
{
    sfree(desc);
}
