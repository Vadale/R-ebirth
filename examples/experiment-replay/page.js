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
