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
const sourceSel = $("source-select");
const sourceNote = $("source-note");
const deviceSel = $("device-select");
const deviceWrap = $("device-picker-wrap");
const btnRefreshDevices = $("btn-refresh-devices");
const sumHead  = $("summary-heading");
const sumStatusEl = $("summary-status");
const sumStatusLabel = $("summary-status-label");
const sumStatusSub = $("summary-status-sub");
const progressFill = $("progress-fill");
const sumErrorEl = $("summary-error");
const sumErrorMsg = $("summary-error-msg");
const btnRetrySummary = $("btn-retry-summary");
const pastCard = $("past-card");
const pastList = $("past-list");
const pastEmpty = $("past-empty");
const refreshPast = $("refresh-past");
const audioWarn = $("audio-warning");
const audioWarnMsg = $("audio-warning-msg");
const audioWarnTitle = $("audio-warning-title");
const levelHint = $("level-hint");

// Audio state.
//   recordingStream  : the stream actually fed to MediaRecorder
//   micStream        : raw mic stream (only set when source is mic or mix)
//   sysStream        : raw system/tab stream (only set when source is system or mix)
//   mixCtx / mixDest : Web Audio nodes used to mix mic + system together
let recordingStream = null;
let micStream = null;
let sysStream = null;
let mixCtx = null;
let mixDest = null;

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

// ---------- Audio source / device picker ----------

const SOURCE_NOTES = {
  mic: "Records only your microphone. Best for in-person meetings or if you're calling in and just want your own voice captured.",
  system: "Captures the meeting audio (everyone else). When Chrome's share dialog appears: " +
          "for Teams/Zoom in the browser, pick the meeting TAB and tick \"Share tab audio\"; " +
          "for Teams Desktop, pick \"Entire Screen\" and tick \"Share system audio\" " +
          "(Chrome on macOS supports this since v105). " +
          "If \"Share audio\" isn't checked you'll get a silent recording.",
  mix:    "Records your microphone AND the meeting audio (recommended for online meetings). " +
          "Two prompts appear: first the share dialog (pick the Teams tab + \"Share tab audio\", " +
          "or \"Entire Screen\" + \"Share system audio\"), then your microphone. " +
          "If the share dialog has no audio checkbox available, the meeting audio won't be captured.",
};

function updateSourceNote() {
  const note = SOURCE_NOTES[sourceSel.value] || "";
  if (note) { sourceNote.hidden = false; sourceNote.textContent = note; }
  else { sourceNote.hidden = true; sourceNote.textContent = ""; }
  // Device picker is only meaningful when the mic is involved.
  const usesMic = sourceSel.value === "mic" || sourceSel.value === "mix";
  deviceWrap.style.display = usesMic ? "" : "none";
}

sourceSel.addEventListener("change", () => {
  localStorage.setItem("mr.source", sourceSel.value);
  updateSourceNote();
});
deviceSel.addEventListener("change", () => {
  localStorage.setItem("mr.deviceId", deviceSel.value);
});

async function refreshAudioDevices() {
  try {
    const devs = await navigator.mediaDevices.enumerateDevices();
    const inputs = devs.filter(d => d.kind === "audioinput");
    const saved = localStorage.getItem("mr.deviceId") || "";
    deviceSel.innerHTML = "";
    const def = document.createElement("option");
    def.value = ""; def.textContent = "Default microphone";
    deviceSel.appendChild(def);
    for (const d of inputs) {
      const opt = document.createElement("option");
      opt.value = d.deviceId;
      opt.textContent = d.label || `Microphone ${deviceSel.length}`;
      deviceSel.appendChild(opt);
    }
    if ([...deviceSel.options].some(o => o.value === saved)) {
      deviceSel.value = saved;
    }
  } catch (e) {
    console.warn("enumerateDevices failed", e);
  }
}

btnRefreshDevices.addEventListener("click", async (e) => {
  e.preventDefault();
  // Briefly request mic permission so device labels become visible.
  try {
    const tmp = await navigator.mediaDevices.getUserMedia({ audio: true });
    tmp.getTracks().forEach(t => t.stop());
  } catch (_) {}
  refreshAudioDevices();
});

navigator.mediaDevices?.addEventListener?.("devicechange", refreshAudioDevices);

// Restore last picks.
const savedSource = localStorage.getItem("mr.source");
if (savedSource && [...sourceSel.options].some(o => o.value === savedSource)) {
  sourceSel.value = savedSource;
}
updateSourceNote();
refreshAudioDevices();

// ---------- Stream acquisition ----------

async function getMicStream(deviceId) {
  // Important: NO sampleRate / channelCount constraints. Pinning these on
  // macOS Chrome takes the input device into an exclusive configuration
  // that prevents Teams/Zoom/etc. from also using the microphone.
  const constraints = {
    audio: {
      echoCancellation: true,
      noiseSuppression: true,
      autoGainControl: true,
      ...(deviceId ? { deviceId: { exact: deviceId } } : {}),
    },
  };
  return await navigator.mediaDevices.getUserMedia(constraints);
}

async function getSystemStream() {
  if (!navigator.mediaDevices.getDisplayMedia) {
    throw new Error("Your browser doesn't support capturing system / tab audio. Use Chrome or Edge.");
  }
  // We request video so the share-picker shows up; we drop the video track
  // immediately after. We DON'T restrict displaySurface so the user can pick:
  //   - "Chrome Tab"     -> "Share tab audio" (Teams/Zoom web)
  //   - "Entire Screen"  -> "Share system audio" (Teams Desktop, macOS 12+)
  //   - "Window"         -> usually no audio (browser limitation)
  const stream = await navigator.mediaDevices.getDisplayMedia({
    video: true,
    audio: { echoCancellation: false, noiseSuppression: false, autoGainControl: false },
    selfBrowserSurface: "include",
    systemAudio: "include",
    surfaceSwitching: "include",
  });
  if (stream.getAudioTracks().length === 0) {
    stream.getTracks().forEach(t => t.stop());
    throw new Error(
      "No audio was shared. In the share dialog tick \"Share tab audio\" " +
      "(if you picked a Chrome tab) or \"Share system audio\" (if you " +
      "picked \"Entire Screen\"). Sharing a single Window can't include " +
      "audio — pick the whole screen or the meeting's browser tab instead."
    );
  }
  stream.getVideoTracks().forEach(t => { t.stop(); stream.removeTrack(t); });
  return stream;
}

async function acquireRecordingStream(source, deviceId) {
  if (source === "mic") {
    micStream = await getMicStream(deviceId);
    return micStream;
  }
  if (source === "system") {
    sysStream = await getSystemStream();
    return new MediaStream(sysStream.getAudioTracks());
  }
  if (source === "mix") {
    // Acquire system audio FIRST so the share-picker isn't covered by the
    // mic-permission prompt and the user sees both prompts in order.
    sysStream = await getSystemStream();
    micStream = await getMicStream(deviceId);

    mixCtx = new (window.AudioContext || window.webkitAudioContext)();
    mixDest = mixCtx.createMediaStreamDestination();
    const micGain = mixCtx.createGain(); micGain.gain.value = 1.0;
    const sysGain = mixCtx.createGain(); sysGain.gain.value = 1.0;
    mixCtx.createMediaStreamSource(micStream).connect(micGain).connect(mixDest);
    mixCtx.createMediaStreamSource(new MediaStream(sysStream.getAudioTracks()))
          .connect(sysGain).connect(mixDest);
    return mixDest.stream;
  }
  throw new Error("Unknown source: " + source);
}

function teardownAudio() {
  if (recordingStream) {
    try { recordingStream.getTracks().forEach(t => t.stop()); } catch (_) {}
  }
  if (micStream) {
    try { micStream.getTracks().forEach(t => t.stop()); } catch (_) {}
  }
  if (sysStream) {
    try { sysStream.getTracks().forEach(t => t.stop()); } catch (_) {}
  }
  if (mixCtx) {
    try { mixCtx.close(); } catch (_) {}
  }
  recordingStream = null; micStream = null; sysStream = null;
  mixCtx = null; mixDest = null;
}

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

// Rolling peak across the level-meter samples — used to decide if the input
// is essentially silent and to drive the client-side warning banner.
let levelStartMs = 0;
let recentPeak = 0;            // 0..1, decays
let observedAnyAudio = false;  // sticky once peak exceeds threshold

const SILENCE_PEAK = 0.04;     // ~ -28 dBFS — anything quieter than this is "no speech"
const SILENT_WARN_AFTER_MS = 4000;  // warn if still silent after 4s

function startLevelMeter() {
  audioCtx = new (window.AudioContext || window.webkitAudioContext)();
  const src = audioCtx.createMediaStreamSource(recordingStream);
  analyser = audioCtx.createAnalyser();
  analyser.fftSize = 1024;
  src.connect(analyser);
  const buf = new Uint8Array(analyser.fftSize);
  levelStartMs = performance.now();
  recentPeak = 0;
  observedAnyAudio = false;
  levelEl.classList.remove("silent");
  levelHint.textContent = "Speak normally — the bar should reach the orange/green zone.";
  levelHint.className = "level-hint";

  const tick = () => {
    analyser.getByteTimeDomainData(buf);
    let peak = 0;
    for (let i = 0; i < buf.length; i++) {
      const v = Math.abs(buf[i] - 128) / 128;
      if (v > peak) peak = v;
    }
    // Smooth decay so the bar doesn't strobe.
    recentPeak = Math.max(peak, recentPeak * 0.85);
    if (peak > SILENCE_PEAK * 2) observedAnyAudio = true;

    const pct = Math.min(100, recentPeak * 220);
    levelEl.style.width = pct.toFixed(1) + "%";

    const elapsed = performance.now() - levelStartMs;
    if (!observedAnyAudio && elapsed > SILENT_WARN_AFTER_MS) {
      levelEl.classList.add("silent");
      showAudioWarning(
        "No microphone signal detected",
        clientSilenceHint()
      );
      levelHint.textContent = "Bar isn't moving — see warning above.";
      levelHint.className = "level-hint bad";
    } else if (observedAnyAudio) {
      levelEl.classList.remove("silent");
      // Don't hide a *server-side* warning here (it may be more authoritative);
      // only hide the client-side "no mic signal" one.
      if (audioWarn._source === "client") hideAudioWarning();
      levelHint.textContent = "Audio looks good — speak normally.";
      levelHint.className = "level-hint";
    }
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
  levelEl.classList.remove("silent");
}

function clientSilenceHint() {
  const src = sourceSel.value;
  if (src === "mic") {
    return "Your microphone isn't producing any signal. Check that it's not muted, " +
           "that another app (Teams, Zoom) doesn't have it open exclusively, and " +
           "that the right input device is selected above.";
  }
  if (src === "system") {
    return "No audio is coming from the share you picked. Stop the recording and " +
           "start again, then in the share dialog tick \"Share tab audio\" (for a " +
           "browser tab) or \"Share system audio\" (for \"Entire Screen\"). Sharing " +
           "a single Window doesn't include audio.";
  }
  return "No audio is coming through. Either your microphone is muted/busy, OR the " +
         "share dialog didn't have \"Share audio\" enabled. Stop the recording, " +
         "fix the source, and start again.";
}

function showAudioWarning(title, msg, source = "client") {
  audioWarnTitle.textContent = title || "No audio detected";
  audioWarnMsg.textContent = msg || "";
  audioWarn.hidden = false;
  audioWarn._source = source;
}
function hideAudioWarning() {
  audioWarn.hidden = true;
  audioWarn._source = null;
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
  const mr = new MediaRecorder(recordingStream, mime ? { mimeType: mime, audioBitsPerSecond: 64_000 } : undefined);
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
    recordingStream = await acquireRecordingStream(sourceSel.value, deviceSel.value || undefined);
  } catch (e) {
    teardownAudio();
    alert("Could not start audio capture:\n\n" + (e.message || e));
    btnStart.disabled = false;
    return;
  }
  // Some screen-share UIs let the user click "Stop sharing" mid-meeting; if
  // that happens we want the recorder to fall back gracefully.
  if (sysStream) {
    sysStream.getAudioTracks().forEach(t => {
      t.addEventListener("ended", () => {
        if (isRecording) console.warn("System audio share was stopped externally.");
      });
    });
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
  hideSummaryStatus();
  dlT.hidden = true;
  dlS.hidden = true;
  chunkEl.textContent = "0";
  pendEl.textContent = "0";
  detEl.textContent = (j.language?.display) || "—";
  langSel.disabled = true;
  lastSummaryStatus = "idle";
  activeMeetingId = null;
  hideAudioWarning();

  startLevelMeter();
  startTimer();

  isRecording = true;
  btnStart.classList.add("recording");
  btnStart.textContent = "● Recording…";
  btnStop.disabled = false;
  pastCard.classList.add("locked");
  sourceSel.disabled = true;
  deviceSel.disabled = true;
  btnRefreshDevices.disabled = true;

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

  await new Promise((resolve) => {
    if (!mediaRecorder || mediaRecorder.state === "inactive") return resolve();
    stopResolver = resolve;
    mediaRecorder.stop();
  });

  teardownAudio();
  stopLevelMeter();
  stopTimer();
  langSel.disabled = false;
  sourceSel.disabled = false;
  deviceSel.disabled = false;
  btnRefreshDevices.disabled = false;
  pastCard.classList.remove("locked");

  // Show the summary card immediately with a "preparing…" status so the
  // user sees something is happening even before LM Studio responds.
  showSummaryStatus("Finalizing transcription…", "");
  await pollSession();

  // Kick off summarization on the backend and let the poller drive the UI.
  try {
    const r = await fetch(`/sessions/${sessionId}/finalize`, { method: "POST" });
    if (!r.ok) {
      const msg = await r.text();
      showSummaryError(`Server returned ${r.status}: ${msg}`);
      btnStart.disabled = false;
      return;
    }
    showSummaryStatus("Generating summary…", "Sending transcript to LM Studio");
    btnStart.disabled = false;
    // pollInterval is still running and will update us as status changes.
  } catch (e) {
    showSummaryError("Could not reach the local server: " + e.message);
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
    // Server-side audio warning takes precedence (it's based on what was
    // actually decoded by Whisper, not just what the meter thought).
    if (j.audio && j.audio.warning) {
      showAudioWarning("I'm not hearing any speech", j.audio.warning, "server");
    } else if (j.audio && j.audio.non_silent_chunks > 0 && audioWarn._source === "server") {
      hideAudioWarning();
    }
    handleSummaryStatus(j);
  } catch (_) {}
}

// ---------- Summary status UI ----------

function showSummaryStatus(label, sub) {
  sumCard.hidden = false;
  sumStatusEl.hidden = false;
  sumErrorEl.hidden = true;
  sumEl.innerHTML = "";
  sumStatusLabel.textContent = label || "Generating summary…";
  sumStatusSub.textContent = sub || "";
  sumHead.textContent = "Meeting Brief";
}

function setSummaryProgress(step, total, label) {
  sumStatusLabel.textContent = label || "Generating summary…";
  if (total > 0) {
    const pct = Math.max(2, Math.min(100, (step / total) * 100));
    progressFill.style.width = pct.toFixed(1) + "%";
    sumStatusSub.textContent = `Step ${step} of ${total}`;
  } else {
    progressFill.style.width = "8%";
    sumStatusSub.textContent = "";
  }
}

function showSummaryError(msg) {
  sumCard.hidden = false;
  sumStatusEl.hidden = true;
  sumErrorEl.hidden = false;
  sumErrorMsg.textContent = msg || "Unknown error.";
  sumEl.innerHTML = "";
  sumHead.textContent = "Meeting Brief";
}

function hideSummaryStatus() {
  sumStatusEl.hidden = true;
  sumErrorEl.hidden = true;
}

let lastSummaryStatus = "idle";

function handleSummaryStatus(sessionJson) {
  const s = sessionJson.summarization;
  if (!s) return;

  if (s.status === "running") {
    showSummaryStatus("Generating summary…", "");
    setSummaryProgress(s.step || 0, s.total || 0, s.label || "Working…");
    lastSummaryStatus = "running";
    return;
  }

  if (s.status === "error") {
    showSummaryError(s.error || "LM Studio error.");
    lastSummaryStatus = "error";
    // Stop polling once we have a terminal state.
    if (pollInterval) { clearInterval(pollInterval); pollInterval = null; }
    return;
  }

  if (s.status === "done" && sessionJson.summary) {
    hideSummaryStatus();
    renderSummary(sessionJson.summary.markdown, extractTitle(sessionJson.summary.markdown));
    dlT.href = `/meetings/${sessionId}/transcript.txt`;
    dlT.hidden = false;
    dlS.href = `/meetings/${sessionId}/summary.md`;
    dlS.hidden = false;
    if (lastSummaryStatus !== "done") {
      loadPastMeetings(sessionId);
    }
    lastSummaryStatus = "done";
    if (pollInterval) { clearInterval(pollInterval); pollInterval = null; }
  }
}

function extractTitle(md) {
  for (const line of (md || "").split("\n")) {
    const t = line.trim();
    if (t.startsWith("# ")) return t.slice(2).trim();
  }
  return "Meeting Brief";
}

btnRetrySummary.addEventListener("click", async () => {
  if (!sessionId) return;
  showSummaryStatus("Retrying summary…", "Sending transcript to LM Studio");
  try {
    const r = await fetch(`/sessions/${sessionId}/summarize/retry`, { method: "POST" });
    if (!r.ok) {
      showSummaryError(`Server returned ${r.status}: ${await r.text()}`);
      return;
    }
    // Restart the poller.
    if (!pollInterval) pollInterval = setInterval(pollSession, POLL_MS);
  } catch (e) {
    showSummaryError("Could not reach the local server: " + e.message);
  }
});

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

    if (m.has_summary) {
      const dlSum = document.createElement("a");
      dlSum.href = `/meetings/${m.id}/summary.md`;
      dlSum.textContent = "Summary";
      dlSum.title = "Download summary (.md)";
      dlSum.addEventListener("click", e => e.stopPropagation());
      actions.appendChild(dlSum);
    } else {
      const gen = document.createElement("button");
      gen.textContent = "Generate summary";
      gen.title = "Run summarization now (LM Studio must be running)";
      gen.addEventListener("click", async (e) => {
        e.stopPropagation();
        gen.disabled = true;
        gen.textContent = "Generating…";
        try {
          const r = await fetch(`/meetings/${m.id}/summarize`, { method: "POST" });
          if (!r.ok) {
            alert("Failed: " + (await r.text()));
            gen.disabled = false;
            gen.textContent = "Generate summary";
            return;
          }
          openMeeting(m.id);
          sessionId = m.id;
          if (!pollInterval) pollInterval = setInterval(pollSession, POLL_MS);
        } catch (err) {
          alert("Failed: " + err.message);
          gen.disabled = false;
          gen.textContent = "Generate summary";
        }
      });
      actions.appendChild(gen);
    }

    if (m.has_transcript) {
      const dlTr = document.createElement("a");
      dlTr.href = `/meetings/${m.id}/transcript.txt`;
      dlTr.textContent = "Transcript";
      dlTr.title = "Download transcript (.txt)";
      dlTr.addEventListener("click", e => e.stopPropagation());
      actions.appendChild(dlTr);
    }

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
    actions.appendChild(del);

    li.append(title, meta, actions);
    li.addEventListener("click", () => openMeeting(m.id));
    pastList.appendChild(li);
  }
}

async function openMeeting(id) {
  if (isRecording) return;
  try {
    const r = await fetch(`/meetings/${id}`);
    if (!r.ok) { alert("Could not load meeting"); return; }
    const j = await r.json();
    activeMeetingId = id;
    sessionId = id;  // so Retry-summary etc. target this meeting

    trEl.textContent = j.transcript || "(transcript missing)";
    trEl.scrollTop = 0;
    dlT.href = `/meetings/${id}/transcript.txt`;
    dlT.hidden = false;

    if (j.summary_markdown && j.summary_markdown.trim()) {
      hideSummaryStatus();
      dlS.href = `/meetings/${id}/summary.md`;
      dlS.hidden = false;
      renderSummary(j.summary_markdown, j.meta?.title);
    } else {
      dlS.hidden = true;
      sumCard.hidden = false;
      hideSummaryStatus();
      showSummaryError(
        "This meeting was recorded but never summarized. Click Retry to " +
        "generate the summary now (LM Studio must be running)."
      );
    }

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
