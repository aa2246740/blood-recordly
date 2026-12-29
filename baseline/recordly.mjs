// Recordly, Young Yu Chen 与贡献者，AGPL-3.0。快照与裁剪说明见 README.md。
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFileSync, writeFileSync } from "node:fs";
import { stripTypeScriptTypes } from "node:module";
import { createInterface } from "node:readline";

function source(name, sha256, firstLine) {
    const text = readFileSync(new URL(`upstream/${name}.ts`, import.meta.url), "utf8");
    assert.equal(createHash("sha256").update(text).digest("hex"), sha256, name);
    // 去掉原模块的 import / re-export，保留函数体和模块内常量。
    return text.split("\n").slice(firstLine - 1).join("\n");
}

const presses = source("cursorPress", "33c2001d2fb432a9faad11fbf567c1c92a6694c2f281fac47181eaa451444554", 3);
const candidates = source("cursorInteractionCandidates", "7761e53e0efb4b0f3276428d2225539d484dcf974ed5025444879b1265bc9376", 5);
const utils = source("zoomSuggestionUtils", "ba14f5f486f8357227dbe8678626662feaacf25c0c75c27a8782ed2fd31355f2", 20);
const suffix = utils.slice(utils.indexOf("\tif (clickCandidates.length === 0)"));
// 完整入口保持原样。第二个入口直接拼接原函数第 239 行至末尾，供同范围计时。
// 仅使用无剪辑映射的单段路径。固定动画时长，不调用弹簧动画时长计算模块。
const bundle = `
${presses}
${candidates}
function getZoomPresentationTiming() {
    return { entryMs: 250, exitMs: 250, zoomInDurationMs: 250 };
}
${utils}
export function fromCandidates({ clickCandidates, totalMs, reservedSpans, clipRegions = [], motion }) {
${suffix}`;
const file = new URL("../.build/baseline-recordly.mjs", import.meta.url);
writeFileSync(file, stripTypeScriptTypes(bundle));
const { buildInteractionZoomSuggestions, fromCandidates, normalizeCursorTelemetry,
        detectInteractionCandidates } = await import(file.href);

function prepare({ clicks, reserved, duration }) {
    const cursorTelemetry = [], reservedSpans = [];
    for (let i = 0; i < clicks.length; i += 3) {
        cursorTelemetry.push({ timeMs: clicks[i], cx: clicks[i+1] / 1e6,
                               cy: clicks[i+2] / 1e6, interactionType: "click" });
    }
    for (let i = 0; i < reserved.length; i += 2) {
        reservedSpans.push({ start: reserved[i], end: reserved[i+1] });
    }
    const normalized = normalizeCursorTelemetry(cursorTelemetry, duration);
    const clickCandidates = detectInteractionCandidates(normalized, duration)
        .filter(c => c.source === "explicit");
    assert.equal(clickCandidates.length, cursorTelemetry.length);
    for (const [i, c] of clickCandidates.entries()) {
        const { timeMs, cx, cy } = cursorTelemetry[i];
        assert(c.centerTimeMs === timeMs && c.endTimeMs === timeMs &&
               c.focus.cx === cx && c.focus.cy === cy && c.strength === clickCandidates[0].strength,
               `点击 ${i} 的时间、焦点或强度不匹配`);
    }
    return { cursorTelemetry, clickCandidates, totalMs: duration, reservedSpans };
}

const lines = createInterface({ input: process.stdin });
let input;
for await (const line of lines) {
    const request = JSON.parse(line);
    if (request.clicks) {
        input = prepare(request);
        continue;
    }
    const { mode, calls, count } = request;
    const fn = mode === "entry" ? buildInteractionZoomSuggestions : fromCandidates;
    let result;
    const start = process.hrtime.bigint();
    for (let i = 0; i < calls; ++i) {
        result = fn(input);
        if (result.suggestions.length !== count) throw Error("原版返回的片段数不符");
    }
    const ns = Number(process.hrtime.bigint() - start);
    assert.equal(result.status, "ok");
    const out = result.suggestions.flatMap(({ start, end, focus }) =>
        [start, end, Math.round(focus.cx * 1e6), Math.round(focus.cy * 1e6)]);
    console.log(JSON.stringify({ ns, out }));
}
