// Called from check-blind.R. Test the exact script embedded in the offline file.
"use strict";
const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");
const [input, output] = process.argv.slice(2);

// Extract inline scripts from the trusted review template.
function scriptBodies(html) {
  const scripts = /<script(?:[\s/][^>]*)?>([\s\S]*?)<\/script(?:[\s/][^>]*)?>/gi;
  return Array.from(html.matchAll(scripts), match => match[1]);
}

assert.deepEqual(
  scriptBodies("<SCRIPT>First</sCrIpT><ScRiPt>Second</SCRIPT>"),
  ["First", "Second"]
);

// Browsers still end a script when its closing tag has stray attributes.
assert.deepEqual(scriptBodies("<script>Only</script\t\n extra>"), ["Only"]);

const html = fs.readFileSync("blind-review.html", "utf8");
const scripts = scriptBodies(html);
assert.equal(scripts.length, 2);
assert.match(html, /default-src 'none'/);
assert.doesNotMatch(html, /https?:\/\/|innerHTML|localStorage|<script[^>]+src=/i);
const api = {};
new vm.Script(scripts[0]).runInNewContext(api);
new vm.Script(scripts[1]); // Also check syntax of the DOM bindings.

const csv = fs.readFileSync(input, "utf8");
assert.doesNotMatch(csv, /private_one|private_two|qwen2\.5-0\.5b-instruct-q8_0|qwen2\.5-1\.5b-instruct-q4_k_m/);
const rows = api.readSheet(csv);
assert.equal(rows.length, 5);
assert.equal(rows[0].case_id, "001");
assert.equal(rows[0].text_a, 'Città, "München"\n東京 </script>');
assert.equal(rows[0].text_b, "NA");
assert.equal(rows[0].left, 'Label: "Bus, \\"tram\\"" | Source: A1');
assert.equal(api.readSheet(csv.replaceAll("\n", "\r\n")).length, 5);
assert.equal(api.writeSheet(rows), csv);
assert.throws(() => api.readSheet(csv.replace('"right"', '"role"')), /columns/);
const full = Array.from({ length: 64 }, (_, i) => ({ ...rows[0], case_id: "case" + i }));
assert.equal(api.readSheet(api.writeSheet(full)).length, 64);
assert.throws(() => api.readSheet(api.writeSheet([...full, rows[1]])), /64-case/);
assert.throws(() => api.readSheet(csv.replace('"two"', '"001"')), /case/i);
assert.throws(() => api.readSheet(csv.replace(/run_[0-9a-f]{64}/, "run_" + "f".repeat(64))), /study/);
assert.throws(() => api.readSheet(csv.replace("Source: A1", "Source: foreign")), /source/i);
assert.throws(() => api.readSheet(csv.trim().slice(0, -1)), /CSV/);
assert.throws(() => api.readSheet(csv + ","), /CSV/);
assert.throws(() => api.readSheet(csv.replace("First", "A\0B")), /CSV/);
assert.throws(() => api.readSheet(csv.replace(',""\n', ',"A"\n')), /choice/i);
assert.equal(api.canChoose(rows[1], "left"), false);
assert.equal(api.canChoose(rows[1], "right"), true);
assert.equal(api.canChoose(rows[2], "right"), false);
assert.equal(api.canChoose(rows[2], "left"), false);
assert.equal(api.canChoose(rows[3], "left"), false);
assert.equal(api.canChoose(rows[3], "right"), true);
rows[2].choice = "left";
assert.throws(() => api.writeSheet(rows), /choice/i);
["left", "right", "tie", "insufficient", ""].forEach((choice, i) => { rows[i].choice = choice; });
const saved = api.writeSheet(rows);
assert.deepEqual(api.readSheet(saved), rows);
fs.writeFileSync(output, saved, { flag: "wx" });
