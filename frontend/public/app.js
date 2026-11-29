// No frameworks, no third-party scripts, no innerHTML: all API data is written with
// textContent / setAttribute, so it can never be interpreted as HTML (XSS-safe by construction).
"use strict";

const REFRESH_MS = 5 * 60 * 1000;
const SVG_NS = "http://www.w3.org/2000/svg";

// WMO weather interpretation codes -> [icon, description]
const WMO = {
  0: ["☀️", "Clear sky"], 1: ["🌤️", "Mainly clear"], 2: ["⛅", "Partly cloudy"], 3: ["☁️", "Overcast"],
  45: ["🌫️", "Fog"], 48: ["🌫️", "Rime fog"],
  51: ["🌦️", "Light drizzle"], 53: ["🌦️", "Drizzle"], 55: ["🌧️", "Dense drizzle"],
  56: ["🌧️", "Freezing drizzle"], 57: ["🌧️", "Freezing drizzle"],
  61: ["🌦️", "Light rain"], 63: ["🌧️", "Rain"], 65: ["🌧️", "Heavy rain"],
  66: ["🌧️", "Freezing rain"], 67: ["🌧️", "Freezing rain"],
  71: ["🌨️", "Light snow"], 73: ["🌨️", "Snow"], 75: ["❄️", "Heavy snow"], 77: ["🌨️", "Snow grains"],
  80: ["🌦️", "Rain showers"], 81: ["🌧️", "Rain showers"], 82: ["⛈️", "Violent showers"],
  85: ["🌨️", "Snow showers"], 86: ["❄️", "Snow showers"],
  95: ["⛈️", "Thunderstorm"], 96: ["⛈️", "Thunderstorm, hail"], 99: ["⛈️", "Thunderstorm, hail"],
};

const state = { selectedId: null, hours: 24 };

function el(tag, className, text) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text !== undefined) node.textContent = text;
  return node;
}

async function getJSON(url) {
  const res = await fetch(url, { headers: { Accept: "application/json" } });
  if (!res.ok) throw new Error(`HTTP ${res.status}`);
  return res.json();
}

function renderCards(items) {
  const cards = document.getElementById("cards");
  cards.replaceChildren();
  for (const { location, current } of items) {
    const card = el("button", "card");
    card.type = "button";
    card.dataset.id = String(location.id);
    if (location.id === state.selectedId) card.classList.add("selected");

    const [icon, desc] = current ? (WMO[current.weather_code] || ["🌡️", "Unknown"]) : ["⏳", "Waiting for data"];
    card.append(el("span", "icon", icon), el("div", "name", location.name), el("div", "muted", location.country));
    if (current) {
      card.append(
        el("div", "temp", `${Math.round(current.temperature_c)}°C`),
        el("div", "details", `${desc} · feels ${Math.round(current.apparent_temperature_c)}°C`),
        el("div", "details", `💧 ${current.relative_humidity_pct}%  ·  💨 ${Math.round(current.wind_speed_kmh)} km/h`),
      );
    } else {
      card.append(el("div", "details", desc));
    }
    card.addEventListener("click", () => selectLocation(location));
    cards.append(card);
  }
}

async function loadCurrent() {
  const status = document.getElementById("status");
  try {
    const items = await getJSON("/api/weather/current");
    renderCards(items);
    status.hidden = true;
    document.getElementById("updated").textContent = `Last refresh: ${new Date().toLocaleTimeString()}`;
  } catch (err) {
    status.hidden = false;
    status.textContent = "Could not load weather data. Retrying…";
    console.error(err);
  }
}

function svg(tag, attrs) {
  const node = document.createElementNS(SVG_NS, tag);
  for (const [k, v] of Object.entries(attrs)) node.setAttribute(k, String(v));
  return node;
}

function renderChart(observations) {
  const chart = document.getElementById("chart");
  const empty = document.getElementById("history-empty");
  chart.replaceChildren();
  empty.hidden = observations.length > 0;
  if (observations.length === 0) return;

  const W = 900, H = 260, P = { l: 40, r: 16, t: 10, b: 28 };
  const pts = observations.map((o) => ({ t: Date.parse(o.observed_at), v: o.temperature_c }));
  // X axis always spans the selected window (now - hours .. now), not just the data range.
  const tMax = Date.now(), tMin = tMax - state.hours * 3600 * 1000;
  let vMin = Math.min(...pts.map((p) => p.v)), vMax = Math.max(...pts.map((p) => p.v));
  if (vMax - vMin < 4) { const mid = (vMin + vMax) / 2; vMin = mid - 2; vMax = mid + 2; }
  const x = (t) => P.l + ((Math.max(t, tMin) - tMin) / (tMax - tMin)) * (W - P.l - P.r);
  const y = (v) => P.t + (1 - (v - vMin) / (vMax - vMin)) * (H - P.t - P.b);

  const root = svg("svg", { viewBox: `0 0 ${W} ${H}`, role: "img", "aria-label": "Temperature history" });
  root.append(svg("line", { class: "axis", x1: P.l, x2: W - P.r, y1: H - P.b, y2: H - P.b }));
  for (const v of [vMin, (vMin + vMax) / 2, vMax]) {
    const label = svg("text", { x: P.l - 6, y: y(v) + 4, "text-anchor": "end" });
    label.textContent = `${Math.round(v)}°`;
    root.append(label, svg("line", { class: "axis", x1: P.l, x2: W - P.r, y1: y(v), y2: y(v), opacity: 0.4 }));
  }

  // Fixed locale so the labels match the English UI regardless of browser language.
  const axisFmt = state.hours <= 24
    ? { hour: "2-digit", minute: "2-digit" }
    : { day: "numeric", month: "short" };
  const ticks = 5;
  for (let i = 0; i < ticks; i++) {
    const t = tMin + (i / (ticks - 1)) * (tMax - tMin);
    const anchor = i === 0 ? "start" : i === ticks - 1 ? "end" : "middle";
    const label = svg("text", { x: x(t), y: H - 8, "text-anchor": anchor });
    label.textContent = new Date(t).toLocaleString("en-GB", axisFmt);
    root.append(label, svg("line", { class: "axis", x1: x(t), x2: x(t), y1: H - P.b, y2: H - P.b + 4 }));
  }

  const line = pts.map((p, i) => `${i ? "L" : "M"}${x(p.t).toFixed(1)},${y(p.v).toFixed(1)}`).join(" ");
  if (pts.length > 1) {
    const first = x(pts[0].t), last = x(pts[pts.length - 1].t);
    root.append(
      svg("path", { class: "area", d: `${line} L${last},${H - P.b} L${first},${H - P.b} Z` }),
      svg("path", { class: "line", d: line }),
    );
  }
  // A dot per reading (also makes a single reading visible); hover shows value + time.
  const tipFmt = { weekday: "short", day: "numeric", month: "short", hour: "2-digit", minute: "2-digit" };
  for (const p of pts) {
    const dot = svg("circle", { class: "dot", cx: x(p.t), cy: y(p.v), r: pts.length > 200 ? 1.5 : 3 });
    const tip = svg("title", {});
    tip.textContent = `${p.v.toFixed(1)}°C · ${new Date(p.t).toLocaleString("en-GB", tipFmt)}`;
    dot.append(tip);
    root.append(dot);
  }
  chart.append(root);
}

async function loadHistory() {
  if (state.selectedId === null) return;
  try {
    const data = await getJSON(`/api/locations/${encodeURIComponent(state.selectedId)}/history?hours=${state.hours}`);
    document.getElementById("history-title").textContent = `${data.location.name}: temperature history`;
    renderChart(data.observations);
  } catch (err) {
    console.error(err);
  }
}

function selectLocation(location) {
  state.selectedId = location.id;
  document.querySelectorAll(".card").forEach((c) => c.classList.toggle("selected", c.dataset.id === String(location.id)));
  document.getElementById("history").hidden = false;
  loadHistory();
}

document.querySelectorAll(".ranges button").forEach((btn) => {
  btn.addEventListener("click", () => {
    state.hours = Number(btn.dataset.hours);
    document.querySelectorAll(".ranges button").forEach((b) => b.classList.toggle("active", b === btn));
    loadHistory();
  });
});

loadCurrent();
setInterval(() => { loadCurrent(); loadHistory(); }, REFRESH_MS);
