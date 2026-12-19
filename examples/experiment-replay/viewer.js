"use strict";

const byId = id => document.getElementById(id);
function node(tag, name, text) {
  const el = document.createElement(tag);
  if (name) el.className = name;
  if (text !== undefined) el.textContent = text;
  return el;
}

function table(id) {
  const lines = byId(id).textContent.split("\n").slice(1, -1);
  const fields = lines.shift().split("\t");
  return lines.map(line => {
    const values = line.split("\t");
    return Object.fromEntries(fields.map((key, i) => [key, decodeURIComponent(values[i])]));
  });
}

let promptId = "direct";
let condition = "addition";
let experiment, left, right, count, first, timer;
const slider = byId("position");
const visible = text => text.replaceAll("\n", "↵").replace(/^ /, "␣");
const indexAt = i => (i - 0.5) * 100 / count + "%";
const label = () => condition === "addition" ? "Steered" : "Zero control";

function transcript(rows, key, side, title) {
  const info = experiment.conditions.find(row => row.condition === key);
  const lane = node("div", "lane " + side);
  const head = node("div", "lane-head");
  const stats = rows.length + " tokens · " + Number(info.seconds).toFixed(3) + " s · " +
    (info.finish === "length" ? "Token limit" : "Stop");
  head.append(node("span", "lane-title", title), node("span", "meta", stats));
  const text = node("div", "text");
  rows.forEach((row, i) => {
    const mark = first === i + 1;
    const piece = node("span", "piece", row.piece === "\n" ? "↵\n" : row.piece);
    piece.classList.toggle("shared", !first || i + 1 < first);
    piece.classList.toggle("break", mark);
    piece.title = "Token " + (i + 1) + " · ID " + row.id;
    piece.onclick = () => seek(i + 1);
    text.append(piece);
  });
  const readout = node("div", "readout");
  lane.append(head, text, readout);
  return { rows, lane, text, readout };
}

function paint(position) {
  slider.value = position;
  byId("counter").textContent = "Token " + position + " / " + count;
  byId("prev").disabled = position === 1;
  byId("next").disabled = position === count;
  byId("cursor").style.left = indexAt(position);
  byId("cursor").style.width = 100 / count + "%";
  for (const lane of [left, right]) {
    const row = lane.rows[position - 1];
    lane.text.querySelector(".current")?.classList.remove("current");
    if (row) {
      lane.text.children[position - 1].classList.add("current");
      lane.readout.replaceChildren(node("span", "chip", visible(row.piece)),
        "ID " + row.id + " · " + Math.round(1000 * row.elapsed) + " ms");
    } else {
      lane.readout.textContent = "Run ended at token " + lane.rows.length;
    }
  }
  for (const rail of document.querySelectorAll(".rail")) {
    [...rail.children].forEach((tick, i) => tick.classList.toggle("past", i < position));
  }
  // State k consumed generated IDs 1 through k - 1, excluding the new choice.
  const paired = position <= Math.min(left.rows.length, right.rows.length);
  const history = !paired ? "One run ended · no paired state" :
    first && position > first ? "Different input histories · descriptive comparison only" :
    position === first ? "Same input history · first different choice" :
    "Same input history · same choice";
  byId("history").textContent = history;
  slider.setAttribute("aria-valuetext", byId("counter").textContent + ". " + history);
  const active = right.rows[position - 1];
  const source = (active || left.rows[position - 1]).source;
  byId("source").textContent = "Source position " + source +
    (active ? " · Applied " + (active.coef === "1" ? "+1" : "0") : " · Intervention ended");
}

function pause() {
  clearInterval(timer);
  timer = null;
  const play = byId("play");
  play.title = "Play replay";
  play.setAttribute("aria-label", play.title);
  play.querySelector("path").setAttribute("d", "M7 4v16l13-8z");
}

function seek(position) {
  pause();
  paint(position);
}

byId("play").onclick = () => {
  if (timer) return pause();
  if (+slider.value === count) paint(1);
  const play = byId("play");
  play.title = "Pause replay";
  play.setAttribute("aria-label", play.title);
  play.querySelector("path").setAttribute("d", "M6 4h4v16H6zM14 4h4v16h-4z");
  timer = setInterval(() => {
    paint(+slider.value + 1);
    if (+slider.value === count) pause();
  }, 460);
};
slider.oninput = () => seek(+slider.value);
byId("prev").onclick = () => seek(+slider.value - 1);
byId("next").onclick = () => seek(+slider.value + 1);
byId("jump").onclick = () => seek(first);

function probabilities() {
  const rows = experiment.prob;
  const values = rows.flatMap(row => [row.reference, row.intervention]);
  const scale = Math.max(...values.filter(value => value !== "").map(Number));
  byId("legend").textContent = label();
  byId("prob").replaceChildren();
  for (const row of rows) {
    const bars = node("div");
    const entry = node("div", "bar-row");
    entry.title = "Token ID " + row.id;
    entry.append(node("strong", null, visible(row.piece)), bars);
    for (const [key, side] of [["reference", "base"], ["intervention", "other"]]) {
      const value = row[key];
      const bar = node("i", side);
      bar.style.width = value === "" ? "0" : 100 * value / scale + "%";
      bars.append(bar);
      entry.append(node("b", side, value === "" ? "—" : (100 * value).toFixed(2) + "%"));
    }
    byId("prob").append(entry);
  }
}

function residuals() {
  const rows = [...experiment.residual];
  const sort = byId("sort").value;
  if (sort === "positive") rows.sort((a, b) => b.difference - a.difference);
  if (sort === "negative") rows.sort((a, b) => a.difference - b.difference);
  byId("measure").textContent = label() + " minus baseline · 8 of 896 coordinates";
  const list = byId("residual");
  list.replaceChildren();
  const scale = Math.max(...rows.map(row => Math.abs(row.difference))) || 1;
  for (const row of rows.slice(0, 8)) {
    const delta = Number(row.difference);
    const button = node("button", "shift");
    const axis = node("span", "axis");
    const bar = node("i", delta < 0 ? "negative" : "");
    bar.style[delta < 0 ? "right" : "left"] = "50%";
    bar.style.width = Math.abs(delta) / scale * 50 + "%";
    axis.append(bar);
    button.append("#" + row.neuron, axis, node("strong", null, (delta > 0 ? "+" : "") + delta.toFixed(4)));
    button.onclick = () => {
      for (const item of list.children) item.setAttribute("aria-pressed", String(item === button));
      byId("values").textContent = "Coordinate " + row.neuron + " · Baseline " +
        Number(row.reference).toFixed(5) + " · " + label() + " " + Number(row.intervention).toFixed(5);
    };
    list.append(button);
  }
  list.firstChild.click();
}
byId("sort").onchange = residuals;

function render() {
  const read = key => table(promptId + "-" + key);
  const meta = read("meta")[0];
  const baseline = read("original");
  const compared = read(condition);
  const control = condition === "zero";
  first = control ? null : Number(meta.first);
  count = Math.max(baseline.length, compared.length);
  for (const key of ["direct", "explicit", "addition", "zero"]) {
    byId(key).setAttribute("aria-pressed", String(key === promptId || key === condition));
  }
  experiment = { meta, conditions: read("conditions"), prob: read("prob"), residual: read("residual") };
  if (control) {
    // The builder verified exact first-state equality for the zero run.
    experiment.prob = experiment.prob.filter(row => row.reference !== "");
    for (const row of experiment.prob) row.intervention = row.reference;
    for (const row of experiment.residual) {
      row.intervention = row.reference;
      row.difference = "0";
    }
    experiment.residual.sort((a, b) => a.neuron - b.neuron);
  }
  const rank = row => row.reference === "" ? -1 : Number(row.reference);
  experiment.prob.sort((a, b) => rank(b) - rank(a));
  byId("question").textContent = meta.prompt.replace(/^Question: /, "").replace(/\nAnswer:$/, "");
  byId("jump").disabled = control;
  byId("jump").title = control ? "Identical sampled IDs" : "Go to the first different sampled token";
  byId("diff").textContent = control ? "None" : "Token " + first;
  byId("shared").textContent = (control ? count : first - 1) + " tokens";
  byId("receipt").textContent = (control ? "" : "+") + compared[0].coef + " · State 1";
  byId("site").textContent = "Layer 12 · Residual stream · Source position " + meta.source;
  left = transcript(baseline, "original", "base", "Baseline");
  right = transcript(compared, condition, "other", label());
  byId("responses").replaceChildren(left.lane, right.lane);
  slider.max = count;
  for (const [id, rows] of [["railA", baseline], ["railB", compared]]) {
    const rail = byId(id);
    rail.style.gridTemplateColumns = "repeat(" + count + ", 1fr)";
    rail.replaceChildren(...rows.map(() => node("i")));
  }
  byId("marker").hidden = control;
  if (first) byId("marker").style.left = indexAt(first);
  seek(first || 1);
  probabilities();
  residuals();
}

for (const id of ["direct", "explicit", "zero", "addition"]) {
  byId(id).onclick = () => {
    if (id === "direct" || id === "explicit") promptId = id;
    else condition = id;
    render();
  };
}

byId("info").onclick = () => {
  pause();
  const meta = experiment.meta;
  const settings = byId("settings");
  settings.replaceChildren();
  for (const [name, value] of [
    ["Recorded prompt", meta.prompt],
    ["Model SHA-256", meta.model],
    ["Generation", "Raw text · temperature " + meta.temperature + " · top-p " + meta.top_p +
      " · seed " + meta.seed + " · context " + meta.context + " · limit " + meta.limit],
    ["Requested before generation", "Layer 12 · coefficient " +
      experiment.conditions.find(row => row.condition === condition).coefficient],
    ["First observed by worker audit", "State 1 · coefficient " + right.rows[0].coef +
      " · revision 0 · effective from source position 1"],
    ["Zero control", "The baseline and zero runs match on final text and all sampled IDs."],
    ["Reading the replay", "␣ marks a leading space and ↵ a newline. Times are recorded seconds per call and milliseconds to each state."]
  ]) settings.append(node("dt", null, name), node("dd", null, value));
  byId("details").showModal();
};

byId("export").onclick = () => {
  pause();
  byId("selection").textContent = promptId + " prompt · Baseline vs " + label();
  byId("download").showModal();
};
function csvFor(key) {
  let rows;
  if (key === "timeline") {
    rows = [left, right].flatMap((lane, i) => lane.rows.map((r, j) => ({
      run: i ? condition : "original", state: j + 1, source_pos: r.source,
      token_id: r.id, elapsed_sec: r.elapsed, applied_coef: r.coef
    })));
  } else if (key === "probabilities") {
    rows = experiment.prob.map(r => ({ state: 1, source_pos: experiment.meta.source,
      token_id: r.id, baseline_prob: r.reference, compared_prob: r.intervention }));
  } else {
    rows = experiment.residual.map(r => ({ state: 1, source_pos: experiment.meta.source, layer: 12,
      neuron: r.neuron, baseline: r.reference,
      compared: r.intervention, difference: r.difference }));
  }
  // Only fixed labels and numeric fields are eligible for CSV export.
  const lines = [["prompt", "condition", ...Object.keys(rows[0])],
    ...rows.map(r => [promptId, condition, ...Object.values(r)])];
  return lines.map(row => row.join(",")).join("\r\n") + "\r\n";
}

byId("save").onclick = () => {
  const key = byId("dataset").value;
  const csv = csvFor(key);
  const link = node("a");
  link.download = ["relm", promptId, condition, key].join("-") + ".csv";
  link.href = URL.createObjectURL(new Blob([csv], { type: "text/csv" }));
  link.click();
  setTimeout(() => URL.revokeObjectURL(link.href), 5000);
  byId("download").close();
};

render();
