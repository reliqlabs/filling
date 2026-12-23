/*
 * Worker wrapper around the generator build. Appended to the emscripten
 * output, which defines createGenerator().
 *
 * Protocol: the page posts {params: "20x34"}, we reply with
 * {params, desc} once the puzzle is ready, or {params, desc: null} if
 * the parameters were unusable. One request at a time; a new request
 * while busy simply queues behind it, because the module is
 * single-threaded too.
 */
var generator_module = null;

self.onmessage = async function(event) {
    var params = event.data && event.data.params;
    if (!params) return;

    if (generator_module === null)
        generator_module = await createGenerator();

    /* A fresh seed per request, or every puzzle would be the same one. */
    var seed = String(Date.now()) + ":" + String(Math.random());

    var ptr = generator_module.ccall(
        "generate_description", "number",
        ["string", "string", "number"], [params, seed, seed.length]);

    var desc = ptr ? generator_module.UTF8ToString(ptr) : null;
    if (ptr)
        generator_module.ccall("free_description", null, ["number"], [ptr]);

    self.postMessage({params: params, desc: desc});
};
