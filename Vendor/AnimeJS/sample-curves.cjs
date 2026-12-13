// Regenerate the standalone app's motion curves with node sample-curves.cjs.
const { writeFileSync } = require("node:fs");
const { join } = require("node:path");
const anime = require("./anime.umd.min.js");
anime.engine.useDefaultMainLoop = false;

const curves = {};
for (const ease of ["outQuint", "outCubic", "inOutSine"]) {
    const target = { progress: 0 };
    const animation = anime.animate(target, {
        progress: [0, 1], ease, duration: 1000, autoplay: false
    });
    const values = Array.from({ length: 65 }, (_, index) => {
        animation.seek(index * 1000 / 64);
        return target.progress;
    });
    animation.cancel();
    if (values[0] !== 0 || values[64] !== 1 || !values.every(Number.isFinite)) {
        throw new Error("Invalid curve " + ease);
    }
    curves[ease] = values;
}
writeFileSync(join(__dirname, "PianoMotion.json"), JSON.stringify(curves) + "\n");
