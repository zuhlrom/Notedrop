// Local Meeting Recorder — frontend.
//
// Strategy:
//   * MediaRecorder is restarted every CHUNK_MS so each chunk is a self-
//     contained, decodable WebM file (chunks produced via `timeslice`
//     don't carry EBML headers and can't be transcribed individually).
//   * Each chunk is POSTed to the backend immediately while the next one
//     is already being recorded, so transcription overlaps with capture.
//   * On stop we flush the current chunk, wait for transcription to drain,
//     then call /finalize for the LM-Studio summary.

const CHUNK_MS = 25_000;       // ~25s per chunk -> good Whisper batch size
const POLL_MS = 1_500;         // status polling cadence while recording

const $ = (id) => document.getElementById(id);
const btnStart = $("btn-start");
const btnStop  = $("btn-stop");
const timerEl  = $("timer");
const chunkEl  = $("chunk-count");
const pendEl   = $("pending-count");
const detEl    = $("detected-lang");
const trEl     = $("transcript");
const sumCard  = $("summary-card");
const sumEl    = $("summary");
const dlT      = $("dl-transcript");
const dlS      = $("dl-summary");
const lmDot    = $("lm-dot");
const lmStatus = $("lm-status");
const wsStatus = $("whisper-status");
const levelEl  = $("level");
const langSel  = $("lang-select");
const langNote = $("lang-note");
const sumHead  = $("summary-heading");
const pastCard = $("past-card");
const pastList = $("past-list");
const pastEmpty = $("past-empty");
const refreshPast = $("refresh-past");

let stream = null;
let audioCtx = null;
let analyser = null;
let levelRAF = null;

let mediaRecorder = null;
let stopResolver = null;     // resolved when current MR fully stops
let restartTimer = null;
let isRecording = false;

let sessionId = null;
let chunkIndex = 0;
let timeOffset = 0;          // seconds of audio already uploaded
let segmentStart = 0;        // performance.now() of current MR start
let totalStart = 0;
let timerInterval = null;
let pollInterval = null;

// ---------- Language picker ----------

let LANG_OPTIONS = [];

async function loadLanguages() {
  try {
    const r = await fetch("/languages");
    const j = await r.json();
    LANG_OPTIONS = j.options || [];
    langSel.innerHTML = "";
    for (const opt of LANG_OPTIONS) {
      const o = document.createElement("option");
      o.value = opt.key;
      o.textContent = opt.display;
      langSel.appendChild(o);
    }
    // Default: respect localStorage if set, else "auto"
    const saved = localStorage.getItem("mr.language") || "auto";
    if (LANG_OPTIONS.some(o => o.key === saved)) langSel.value = saved;
    updateLangNote();
  } catch (e) {
    console.error("loadLanguages failed", e);
  }
}

function updateLangNote() {
  const opt = LANG_OPTIONS.find(o => o.key === langSel.value);
  if (opt && opt.note) {
    langNote.textContent = opt.note;
    langNote.hidden = false;
  } else {
    langNote.hidden = true;
    langNote.textContent = "";
  }
}

langSel.addEventListener("change", () => {
  localStorage.setItem("mr.language", langSel.value);
  updateLangNote();
});

loadLanguages();

// ---------- Health ----------

async function refreshHealth() {
  try {
    const r = await fetch("/health");
    const j = await r.json();
    wsStatus.textContent = `Whisper: ${j.whisper_model}`;
    if (j.lmstudio?.ok) {
      lmDot.className = "dot good";
      const m = j.lmstudio.models?.[0] || "unknown";
      lmStatus.textContent = `LM Studio ready (${m})`;
    } else {
      lmDot.className = "dot bad";
      lmStatus.textContent = `LM Studio unreachable at ${j.lmstudio_url}`;
    }
  } catch (e) {
    lmDot.className = "dot bad";
    lmStatus.textContent = "Backend unreachable";
  }
}
refreshHealth();
setInterval(refreshHealth, 10_000);

// ---------- Recording ----------

function pickMime() {
  const candidates = [
    "audio/webm;codecs=opus",
    "audio/webm",
    "audio/ogg;codecs=opus",
    "audio/mp4",
  ];
  for (const m of candidates) {
    if (window.MediaRecorder && MediaRecorder.isTypeSupported(m)) return m;
  }
  return "";
}

function extFromMime(mime) {
  if (mime.includes("webm")) return "webm";
  if (mime.includes("ogg"))  return "ogg";
  if (mime.includes("mp4"))  return "mp4";
  return "bin";
}

function fmtTime(sec) {
  sec = Math.max(0, Math.floor(sec));
  const h = Math.floor(sec / 3600);
  const m = Math.floor((sec % 3600) / 60);
  const s = sec % 60;
  const mm = String(m).padStart(2, "0");
  const ss = String(s).padStart(2, "0");
  return h ? `${h}:${mm}:${ss}` : `${mm}:${ss}`;
}

function startTimer() {
  totalStart = performance.now();
  timerInterval = setInterval(() => {
    timerEl.textContent = fmtTime((performance.now() - totalStart) / 1000);
  }, 250);
}
function stopTimer() {
  clearInterval(timerInterval);
  timerInterval = null;
}

function startLevelMeter() {
  audioCtx = new (window.AudioContext || window.webkitAudioContext)();
  const src = audioCtx.createMediaStreamSource(stream);
  analyser = audioCtx.createAnalyser();
  analyser.fftSize = 1024;
  src.connect(analyser);
  const buf = new Uint8Array(analyser.fftSize);
  const tick = () => {
    analyser.getByteTimeDomainData(buf);
    let peak = 0;
    for (let i = 0; i < buf.length; i++) {
      const v = Math.abs(buf[i] - 128);
      if (v > peak) peak = v;
    }
    const pct = Math.min(100, (peak / 128) * 220);
    levelEl.style.width = pct.toFixed(1) + "%";
    levelRAF = requestAnimationFrame(tick);
  };
  tick();
}
function stopLevelMeter() {
  if (levelRAF) cancelAnimationFrame(levelRAF);
  levelRAF = null;
  if (audioCtx) audioCtx.close().catch(() => {});
  audioCtx = null;
  analyser = null;
  levelEl.style.width = "0%";
}

async function uploadChunk(blob, offsetSeconds) {
  if (!sessionId || !blob || blob.size < 1000) return;
  const fd = new FormData();
  fd.append("audio", blob, `chunk-${chunkIndex}.bin`);
  fd.append("time_offset", String(offsetSeconds));
  chunkIndex++;
  chunkEl.textContent = chunkIndex;
  try {
    const r = await fetch(`/sessions/${sessionId}/chunk`, {
      method: "POST",
      body: fd,
    });
    if (!r.ok) console.error("chunk upload failed", await r.text());
  } catch (e) {
    console.error("chunk upload error", e);
  }
}

function makeRecorder(mime) {
  const parts = [];
  const mr = new MediaRecorder(stream, mime ? { mimeType: mime, audioBitsPerSecond: 64_000 } : undefined);
  mr.ondataavailable = (e) => {
    if (e.data && e.data.size > 0) parts.push(e.data);
  };
  mr.onstop = async () => {
    const blob = new Blob(parts, { type: mr.mimeType || mime || "audio/webm" });
    const segDuration = (performance.now() - segmentStart) / 1000;
    const offset = timeOffset;
    timeOffset += segDuration;
    await uploadChunk(blob, offset);
    if (stopResolver) { stopResolver(); stopResolver = null; }
  };
  return mr;
}

async function startRecording() {
  if (isRecording) return;
  btnStart.disabled = true;
  try {
    stream = await navigator.mediaDevices.getUserMedia({
      audio: {
        echoCancellation: true,
        noiseSuppression: true,
        autoGainControl: true,
        channelCount: 1,
        sampleRate: 16000,
      },
    });
  } catch (e) {
    alert("Microphone permission required: " + e.message);
    btnStart.disabled = false;
    return;
  }

  const mime = pickMime();
  const fd = new FormData();
  fd.append("extension", extFromMime(mime));
  fd.append("language", langSel.value || "auto");
  const r = await fetch("/sessions", { method: "POST", body: fd });
  const j = await r.json();
  sessionId = j.id;
  chunkIndex = 0;
  timeOffset = 0;
  trEl.textContent = "";
  sumCard.hidden = true;
  dlT.hidden = true;
  dlS.hidden = true;
  chunkEl.textContent = "0";
  pendEl.textContent = "0";
  detEl.textContent = (j.language?.display) || "—";
  langSel.disabled = true;

  startLevelMeter();
  startTimer();

  isRecording = true;
  btnStart.classList.add("recording");
  btnStart.textContent = "● Recording…";
  btnStop.disabled = false;
  pastCard.classList.add("locked");

  const cycle = () => {
    segmentStart = performance.now();
    mediaRecorder = makeRecorder(mime);
    mediaRecorder.start();
    restartTimer = setTimeout(() => {
      // Stop current MR; onstop will flush + upload, then start a new one.
      if (!mediaRecorder || mediaRecorder.state !== "recording") return;
      stopResolver = () => {
        if (isRecording) cycle();
      };
      mediaRecorder.stop();
    }, CHUNK_MS);
  };
  cycle();

  pollInterval = setInterval(pollSession, POLL_MS);
}

async function stopRecording() {
  if (!isRecording) return;
  isRecording = false;
  btnStop.disabled = true;
  btnStart.classList.remove("recording");
  btnStart.textContent = "● Start Recording";

  clearTimeout(restartTimer);
  restartTimer = null;

  // Flush the in-flight recorder.
  await new Promise((resolve) => {
    if (!mediaRecorder || mediaRecorder.state === "inactive") return resolve();
    stopResolver = resolve;
    mediaRecorder.stop();
  });

  // Stop the mic
  if (stream) stream.getTracks().forEach(t => t.stop());
  stream = null;
  stopLevelMeter();
  stopTimer();
  langSel.disabled = false;
  pastCard.classList.remove("locked");

  // Drain transcription queue + run summary
  trEl.textContent += "\n\n[Finalizing transcription & summary…]";
  await pollSession();

  try {
    const r = await fetch(`/sessions/${sessionId}/finalize`, { method: "POST" });
    if (!r.ok) {
      const msg = await r.text();
      trEl.textContent += "\n\n[Error: " + msg + "]";
      btnStart.disabled = false;
      return;
    }
    const j = await r.json();
    renderSummary(j.summary.markdown, j.meta?.title);
    dlT.href = `/meetings/${sessionId}/transcript.txt`;
    dlT.hidden = false;
    dlS.href = `/meetings/${sessionId}/summary.md`;
    dlS.hidden = false;
    loadPastMeetings(sessionId);
  } catch (e) {
    trEl.textContent += "\n\n[Error contacting server: " + e.message + "]";
  } finally {
    clearInterval(pollInterval);
    pollInterval = null;
    await pollSession();
    btnStart.disabled = false;
  }
}

async function pollSession() {
  if (!sessionId) return;
  try {
    const r = await fetch(`/sessions/${sessionId}`);
    if (!r.ok) return;
    const j = await r.json();
    pendEl.textContent = j.chunks_pending;
    if (j.language) {
      const eff = j.language.effective_display || j.language.requested_display;
      const code = j.language.detected_code;
      const conf = j.language.detection_confidence;
      if (j.language.requested === "auto" && code) {
        detEl.textContent = `${eff} (${code}, ${(conf * 100).toFixed(0)}%)`;
      } else {
        detEl.textContent = eff;
      }
    }
    if (j.transcript_text) {
      trEl.textContent = j.transcript_text;
      trEl.scrollTop = trEl.scrollHeight;
    }
  } catch (_) {}
}

// ---------- Summary rendering ----------

// Tiny, safe-ish Markdown renderer (good enough for our fixed prompt output).
function renderMarkdown(md) {
  const esc = (s) => s.replace(/[&<>]/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;" }[c]));
  const lines = md.split("\n");
  let html = "";
  let i = 0;

  const inlineFmt = (s) => {
    s = esc(s);
    s = s.replace(/`([^`]+)`/g, "<code>$1</code>");
    s = s.replace(/\*\*([^*]+)\*\*/g, "<strong>$1</strong>");
    s = s.replace(/\*([^*]+)\*/g, "<em>$1</em>");
    return s;
  };

  while (i < lines.length) {
    const line = lines[i];

    // Table
    if (line.includes("|") && lines[i + 1] && /^\s*\|?[\s:-|]+\|?\s*$/.test(lines[i + 1])) {
      const header = line.split("|").map(s => s.trim()).filter(Boolean);
      i += 2;
      const rows = [];
      while (i < lines.length && lines[i].includes("|")) {
        rows.push(lines[i].split("|").map(s => s.trim()).filter((_, idx, arr) => !(idx === 0 && arr[0] === "") && !(idx === arr.length - 1 && arr[arr.length - 1] === "")).map(inlineFmt));
        i++;
      }
      html += "<table><thead><tr>" + header.map(h => `<th>${inlineFmt(h)}</th>`).join("") + "</tr></thead><tbody>";
      for (const row of rows) {
        html += "<tr>" + row.map(c => `<td>${c}</td>`).join("") + "</tr>";
      }
      html += "</tbody></table>";
      continue;
    }

    // Headings
    let m;
    if ((m = /^(#{1,6})\s+(.*)$/.exec(line))) {
      const lvl = m[1].length;
      html += `<h${lvl}>${inlineFmt(m[2])}</h${lvl}>`;
      i++; continue;
    }

    // Lists
    if (/^\s*[-*]\s+/.test(line)) {
      html += "<ul>";
      while (i < lines.length && /^\s*[-*]\s+/.test(lines[i])) {
        html += "<li>" + inlineFmt(lines[i].replace(/^\s*[-*]\s+/, "")) + "</li>";
        i++;
      }
      html += "</ul>"; continue;
    }
    if (/^\s*\d+\.\s+/.test(line)) {
      html += "<ol>";
      while (i < lines.length && /^\s*\d+\.\s+/.test(lines[i])) {
        html += "<li>" + inlineFmt(lines[i].replace(/^\s*\d+\.\s+/, "")) + "</li>";
        i++;
      }
      html += "</ol>"; continue;
    }

    // Blank line
    if (line.trim() === "") { i++; continue; }

    // Paragraph
    let para = line;
    i++;
    while (i < lines.length && lines[i].trim() !== "" && !/^[#\-*\d]/.test(lines[i]) && !lines[i].includes("|")) {
      para += " " + lines[i];
      i++;
    }
    html += `<p>${inlineFmt(para)}</p>`;
  }
  return html;
}

function renderSummary(md, title) {
  sumEl.innerHTML = renderMarkdown(md);
  sumHead.textContent = title || "Meeting Brief";
  sumCard.hidden = false;
  sumCard.scrollIntoView({ behavior: "smooth", block: "start" });
}

// ---------- Past meetings ----------

function fmtDate(epochSec) {
  const d = new Date(epochSec * 1000);
  return d.toLocaleString(undefined, {
    year: "numeric", month: "short", day: "2-digit",
    hour: "2-digit", minute: "2-digit",
  });
}

function fmtDuration(sec) {
  if (!sec) return "—";
  sec = Math.round(sec);
  const m = Math.floor(sec / 60);
  if (m < 60) return `${m} min`;
  const h = Math.floor(m / 60);
  const mm = m % 60;
  return mm ? `${h}h ${mm}m` : `${h}h`;
}

let activeMeetingId = null;

async function loadPastMeetings(highlightId) {
  try {
    const r = await fetch("/meetings");
    const j = await r.json();
    renderPastList(j.meetings || [], highlightId || activeMeetingId);
  } catch (e) {
    console.error("loadPastMeetings", e);
  }
}

function renderPastList(meetings, highlightId) {
  pastList.innerHTML = "";
  if (!meetings.length) {
    pastEmpty.hidden = false;
    return;
  }
  pastEmpty.hidden = true;

  for (const m of meetings) {
    const li = document.createElement("li");
    li.className = "past-item" + (m.id === highlightId ? " active" : "");
    li.dataset.id = m.id;

    const title = document.createElement("div");
    title.className = "past-title";
    title.textContent = m.title || "(untitled)";

    const meta = document.createElement("div");
    meta.className = "past-meta";
    const when = fmtDate(m.finalized_at || m.created_at);
    const dur  = fmtDuration(m.duration_seconds);
    const lang = m.language_display || "";
    meta.textContent = `${when}  ·  ${dur}  ·  ${lang}`;

    const actions = document.createElement("div");
    actions.className = "past-actions";
    const dlSum = document.createElement("a");
    dlSum.href = `/meetings/${m.id}/summary.md`;
    dlSum.textContent = "Summary";
    dlSum.title = "Download summary (.md)";
    dlSum.addEventListener("click", e => e.stopPropagation());
    const dlTr = document.createElement("a");
    dlTr.href = `/meetings/${m.id}/transcript.txt`;
    dlTr.textContent = "Transcript";
    dlTr.title = "Download transcript (.txt)";
    dlTr.addEventListener("click", e => e.stopPropagation());
    const del = document.createElement("button");
    del.className = "delete";
    del.textContent = "Delete";
    del.addEventListener("click", async (e) => {
      e.stopPropagation();
      if (!confirm(`Delete "${m.title}"? This removes the audio, transcript and summary from disk.`)) return;
      const r = await fetch(`/meetings/${m.id}`, { method: "DELETE" });
      if (r.ok) {
        if (activeMeetingId === m.id) {
          activeMeetingId = null;
          sumCard.hidden = true;
          trEl.textContent = "";
        }
        loadPastMeetings();
      } else {
        alert("Delete failed: " + (await r.text()));
      }
    });
    actions.append(dlSum, dlTr, del);

    li.append(title, meta, actions);
    li.addEventListener("click", () => openMeeting(m.id));
    pastList.appendChild(li);
  }
}

async function openMeeting(id) {
  if (isRecording) return;  // safety
  try {
    const r = await fetch(`/meetings/${id}`);
    if (!r.ok) { alert("Could not load meeting"); return; }
    const j = await r.json();
    activeMeetingId = id;

    trEl.textContent = j.transcript || "(transcript missing)";
    trEl.scrollTop = 0;
    dlT.href = `/meetings/${id}/transcript.txt`;
    dlT.hidden = false;
    dlS.href = `/meetings/${id}/summary.md`;
    dlS.hidden = false;
    renderSummary(j.summary_markdown || "_(summary missing)_", j.meta?.title);

    // Highlight the active row.
    for (const li of pastList.children) {
      li.classList.toggle("active", li.dataset.id === id);
    }
  } catch (e) {
    alert("Open failed: " + e.message);
  }
}

refreshPast.addEventListener("click", (e) => {
  e.preventDefault();
  loadPastMeetings();
});

loadPastMeetings();

// ---------- Wire-up ----------

btnStart.addEventListener("click", startRecording);
btnStop .addEventListener("click", stopRecording);

window.addEventListener("beforeunload", (e) => {
  if (isRecording) {
    e.preventDefault();
    e.returnValue = "Recording in progress. Are you sure you want to leave?";
  }
});
