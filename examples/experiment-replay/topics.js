const result = table("result")[0];
const models = table("arms");
const pairs = table("pairs");
const controls = byId("controls") ? table("controls") : [];
const agreement = byId("agreement") ? table("agreement") : [];
const layers = byId("layers") ? table("layers") : [];
const labels = { cited: "Cited", review: "Abstained", invalid_evidence: "Invalid citation or label", error: "Error" };
const splitNames = { development: "Development", validation: "Validation", heldout: "Held out" };
const roles = { current: "Current", challenger: "Challenger" };
const seconds = value => value === "" ? "—" : Number(value).toFixed(3) + " s";
const decimal = value => Number(value).toFixed(3);
const shortId = result.id.slice(4, 12);
const split = byId("split");
const filter = byId("filter");
const jump = byId("jump");
let selected = [];

function overview() {
  const rated = pairs.filter(row => row.choice).length;
  const source = { none: "No ratings", simulated: "Simulated ratings", imported: "Imported ratings" };
  byId("ratingType").textContent = source[result.ratings] + " · " + rated + " of " + pairs.length + " reviewed";
  byId("study").textContent = "Study " + shortId;
  byId("decision").textContent = {
    "insufficient evidence": "Insufficient evidence", switch: "Switch to challenger", retain: "Retain current"
  }[result.decision];
  byId("coverage").textContent = result.groups + " held-out groups · " +
    result.scored + " of " + result.held + " pairs scored";
  byId("interval").textContent = result.lower !== "" ?
    "Mean " + decimal(result.estimate) + " · 95% interval [" + decimal(result.lower) + ", " + decimal(result.upper) + "]" :
    result.held === "0" ? "No cases were reserved for evaluation." :
    "The interval requires eight groups and a score for every held-out pair.";
  for (const [field, label] of [["wins", "Challenger wins"], ["losses", "Current wins"], ["ties", "Ties"],
    ["insufficient", "Insufficient"], ["blank", "Unrated"]]) {
    const item = node("div");
    item.append(node("strong", null, result[field]), label);
    byId("outcomes").append(item);
  }
  for (const arm of models) {
    const head = node("div", "model");
    head.append(node("strong", arm.role, roles[arm.role]), node("span", null, arm.alias),
      node("b", null, seconds(arm.median)));
    const track = node("div", "track");
    const counts = [];
    for (const [field, status] of [["cited", "cited"], ["abstentions", "review"],
      ["invalid", "invalid_evidence"], ["errors", "error"]]) {
      if (+arm[field] === 0) continue;
      const segment = node("span", status);
      segment.style.flexGrow = arm[field];
      segment.title = labels[status] + " · " + arm[field];
      const description = status === "error" && +arm[field] > 1 ? "errors" : labels[status].toLowerCase();
      counts.push(arm[field] + " " + description);
      track.append(segment);
    }
    byId("models").append(head, track, node("div", "counts", counts.join(" · ")));
  }
}

function matches(row) {
  if (split.value && row.split !== split.value) return false;
  const states = [row.current_status, row.challenger_status];
  switch (filter.value) {
    case "changed": return row.current_text !== row.challenger_text;
    case "failed": return states.some(status => status === "error" || status === "invalid_evidence");
    case "abstained": return states.includes("review");
    case "current": return row.score === "-1";
    case "challenger": return row.score === "1";
    case "blank": return !row.choice;
    case "tie": case "insufficient": return row.choice === filter.value;
    case "diagnostic": return agreement.some(x => x.case_id === row.case_id);
    default: return true;
  }
}

function answer(row, role) {
  const box = node("div", "arm " + role);
  const side = role === "challenger" ? row.challenger_side : row.challenger_side === "A" ? "B" : "A";
  const status = row[role + "_status"];
  const head = node("div", "arm-head");
  head.append(node("strong", null, roles[role]), node("span", null, "Blind " + side),
    node("span", "time", seconds(row[role + "_seconds"])));
  const text = node("p", null, labels[status]);
  if (status === "cited") {
    const value = row[role + "_text"];
    const end = value.lastIndexOf('" | Source: ');
    text.textContent = value.slice('Label: "'.length, end).replace(/\\"/g, '"');
    box.append(head, text, node("span", "ref", "Source · " + value.slice(end + '" | Source: '.length)));
  } else {
    box.append(head, text);
  }
  return box;
}

function extraPanels(id) {
  const checks = controls.filter(row => row.case_id === id);
  byId("controlPanel").hidden = !checks.length;
  byId("controlRows").replaceChildren();
  for (const check of checks) {
    const item = node("div");
    item.append(node("strong", null, check.control), node("span", null, labels[check.status] + " · " +
      seconds(check.seconds)), node("span", null, check.vs_baseline === "-" ? "Reference" : check.vs_baseline));
    byId("controlRows").append(item);
  }
  const head = agreement.find(row => row.case_id === id);
  byId("diagnosticPanel").hidden = !head;
  byId("profiles").replaceChildren();
  if (!head) return;
  for (const model of models) {
    const profile = layers.filter(x => x.case_id === id && x.role === model.role);
    const scale = Math.max(...profile.map(x => Number(x.rms))) || 1;
    const plot = node("div", model.role);
    plot.append(node("strong", null, roles[model.role] + " · position " + profile[0].position));
    for (const point of profile) {
      const row = node("div", "level");
      const bar = node("i");
      bar.style.width = 100 * point.rms / scale + "%";
      row.append("L" + point.layer, bar, decimal(point.rms));
      plot.append(row);
    }
    byId("profiles").append(plot);
  }
  byId("agreementText").textContent = "First choice " + (head.top1_equal === "TRUE" ? "matches" : "differs") +
    " · " + head.shared + " shared top-eight IDs · Record " + head.record.slice(0, 10);
}

function show(index) {
  jump.value = String(index);
  const row = selected[index];
  byId("prev").disabled = index === 0;
  byId("next").disabled = index === selected.length - 1;
  byId("counter").textContent = (index + 1) + " of " + selected.length;
  byId("group").textContent = splitNames[row.split] + " · Group " + row.group_id;
  byId("documents").replaceChildren();
  for (const key of ["a", "b"]) {
    const doc = node("div");
    doc.append(node("strong", null, row["doc_" + key]), node("p", null, row["text_" + key]));
    byId("documents").append(doc);
  }
  byId("answers").replaceChildren(answer(row, "current"), answer(row, "challenger"));
  const verdict = row.score === "1" ? "Challenger preferred" :
    row.score === "-1" ? "Current preferred" : row.score === "0" ? "Tie" :
    row.choice ? "Insufficient evidence" : "Unrated";
  const pick = { left: "Choice A", right: "Choice B" }[row.choice] || "Blind review";
  const scope = row.split !== "heldout" ? "Outside held-out set" :
    row.score === "" ? "No score" : "Challenger score " + row.score;
  byId("judgment").replaceChildren(pick, node("strong", null, verdict), node("span", null, scope));
  extraPanels(row.case_id);
}

function refresh() {
  selected = pairs.filter(matches);
  byId("case").hidden = !selected.length;
  byId("empty").hidden = selected.length > 0;
  byId("export").disabled = !selected.length;
  jump.replaceChildren(...selected.map((row, i) => new Option("Case · " + row.case_id, i)));
  if (selected.length) show(0);
  else extraPanels(null);
}
split.onchange = filter.onchange = refresh;
jump.onchange = () => show(Number(jump.value));
byId("prev").onclick = () => show(Number(jump.value) - 1);
byId("next").onclick = () => show(Number(jump.value) + 1);
byId("reset").onclick = () => {
  split.value = "";
  filter.value = "all";
  refresh();
};

byId("info").onclick = () => {
  const list = byId("settings");
  list.replaceChildren();
  const add = (name, value) => list.append(node("dt", null, name), node("dd", null, value));
  add("Study", result.id);
  add("Plan SHA-256", result.plan_id);
  add("Generation call budget", result.max_calls);
  byId("rule").textContent = result.rule;
  if (result.ratings_sha256) add("Rating sheet SHA-256", result.ratings_sha256);
  add("Saved settings", "relm " + result.relm + " · " + result.backend + " · context " + result.context +
    " · seed " + result.seed + " · temperature " + Number(result.temperature) + " · top-p " + Number(result.top_p) +
    " · answer limit " + result.limit + " tokens");
  add("Template", result.template);
  add("Native library SHA-256", result.native);
  for (const arm of models) {
    add(roles[arm.role] + " · " + arm.quantization, arm.alias + "\n" + arm.sha256);
    add("Held-out validity and cost", arm.admissible + " of " + result.held +
      " admissible · median " + seconds(arm.median_seconds));
  }
  add("Held-out scores", "Challenger win +1, current win −1, tie 0. Unrated and insufficient judgments have no score.");
  byId("details").showModal();
};

byId("export").onclick = () => {
  byId("selection").textContent = selected.length + " of " + pairs.length + " cases selected.";
  byId("download").showModal();
};
byId("save").onclick = () => {
  // Export only row indices, fixed codes and numbers. No free text or document IDs.
  const keys = ["index", "split", "current_status", "current_seconds", "challenger_status",
    "challenger_seconds", "challenger_side", "choice", "score"];
  const lines = [["study_id", "ratings", "ratings_sha256", ...keys],
    ...selected.map(row => [result.id, result.ratings, result.ratings_sha256, ...keys.map(k => row[k])])];
  const csv = lines.map(row => row.join(",")).join("\r\n") + "\r\n";
  const a = node("a");
  a.download = "topic-results-" + shortId + ".csv";
  a.href = URL.createObjectURL(new Blob([csv], { type: "text/csv" }));
  a.click();
  setTimeout(() => URL.revokeObjectURL(a.href), 5000);
  byId("download").close();
};

overview();
refresh();
