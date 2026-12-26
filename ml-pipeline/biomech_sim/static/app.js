/* OpenMotra Biomechanical IMU Studio Controller (Safe DOM Builders, Zero innerHTML API Interpolation) */
(() => {
  let exercises = [];
  let simData = null;
  let playing = true;
  let playFrame = 0;
  let playSpeed = 1.0;
  let lastTs = performance.now();
  let seed = 42;
  let realSampleIdx = 0;
  let chartMode = "left";
  let trailSeconds = 2.4;
  let trailBySpeed = false;
  let fetchTimer = null;

  const cam = { yaw: 0.62, pitch: 0.28, dist: 2.85, target: [0, 0.92, 0.12] };
  let dragging = false, lastMouse = [0, 0];

  const c3d = document.getElementById("canvas3d");
  const ctx3d = c3d.getContext("2d");
  const cCharts = document.getElementById("chartsCanvas");
  const ctxC = cCharts.getContext("2d");

  const sliderSpecs = [
    ["reps", v => `${v}`],
    ["tempo_s", v => `${(+v).toFixed(1)} s`],
    ["concentric_ratio", v => `${Math.round(+v * 100)}%`],
    ["tempo_jitter", v => `${Math.round(+v * 100)}%`],
    ["fatigue_slowdown", v => `${Math.round(+v * 100)}%`],
    ["fatigue_rom_decay", v => `${Math.round(+v * 100)}%`],
    ["load_tremor", v => `${Math.round(+v * 100)}%`],
    ["strap_wobble", v => `${Math.round(+v * 100)}%`],
    ["mount_offset_deg", v => `${v}°`],
    ["bilateral_asymmetry", v => `${Math.round(+v * 100)}%`],
    ["stack_clank", v => `${Math.round(+v * 100)}%`],
    ["sensor_noise", v => `${Math.round(+v * 100)}%`],
  ];

  function currentPayload() {
    const p = {
      exercise_id: document.getElementById("exerciseSelect").value,
      left_crown_left: document.getElementById("cb_left_crown_left").checked,
      right_crown_left: document.getElementById("cb_right_crown_left").checked,
      seed,
      real_sample_idx: realSampleIdx,
    };
    for (const [k] of sliderSpecs) {
      p[k] = Number(document.getElementById("s_" + k).value);
    }
    return p;
  }

  function applyModelVersionLabels(ver) {
    const label = ver && ver !== "unavailable" ? `V${ver}` : "Neural";
    document.getElementById("modelBadge").textContent = `50 Hz · ${label}`;
    document.getElementById("repHeaderLabel").textContent = `${label} Rep Counter`;
    document.getElementById("kpiLabelL").textContent = `Left Watch (${label})`;
    document.getElementById("clsHeaderLeft").textContent = `${label} Classifier · Left`;
    document.getElementById("clsHeaderRight").textContent = `${label} Classifier · Right`;
    document.getElementById("densityLegendLabel").textContent = `${label} Rep Density`;
    document.getElementById("loadingPill").textContent = `Simulating 200 Hz kinematics + ${label}…`;
  }

  for (const [k, fmt] of sliderSpecs) {
    const el = document.getElementById("s_" + k);
    const lbl = document.getElementById("v_" + k);
    el.addEventListener("input", () => {
      lbl.textContent = fmt(el.value);
      scheduleSimulate();
    });
  }
  document.getElementById("cb_left_crown_left").addEventListener("change", scheduleSimulate);
  document.getElementById("cb_right_crown_left").addEventListener("change", scheduleSimulate);
  document.getElementById("cb_trail_speed").addEventListener("change", e => { trailBySpeed = e.target.checked; });
  document.getElementById("s_trail_s").addEventListener("input", e => {
    trailSeconds = Number(e.target.value);
    document.getElementById("v_trail_s").textContent = `${trailSeconds.toFixed(1)} s`;
  });

  document.getElementById("exerciseSelect").addEventListener("change", () => {
    const ex = exercises.find(e => e.exercise_id === document.getElementById("exerciseSelect").value);
    if (ex) {
      document.getElementById("s_tempo_s").value = ex.default_tempo_s;
      document.getElementById("v_tempo_s").textContent = `${ex.default_tempo_s.toFixed(1)} s`;
      document.getElementById("exerciseDesc").textContent = ex.description;
      document.getElementById("catBadge").textContent = ex.category.replace("_", " / ");
    }
    realSampleIdx = 0;
    scheduleSimulate(10);
  });

  document.getElementById("btnRegen").addEventListener("click", () => {
    seed = Math.floor(Math.random() * 99999) + 1;
    scheduleSimulate(10);
  });
  document.getElementById("btnNextReal").addEventListener("click", () => {
    realSampleIdx += 1;
    scheduleSimulate(10);
  });
  document.getElementById("btnPlay").addEventListener("click", () => {
    playing = !playing;
    document.getElementById("btnPlay").textContent = playing ? "⏸ Pause" : "▶ Play";
  });
  document.getElementById("speedSelect").addEventListener("change", e => { playSpeed = Number(e.target.value); });
  document.getElementById("scrub").addEventListener("input", e => {
    if (!simData) return;
    playFrame = Number(e.target.value);
    updateReadout();
  });

  document.querySelectorAll("[data-cam]").forEach(btn => {
    btn.addEventListener("click", () => {
      document.querySelectorAll("[data-cam]").forEach(b => b.classList.remove("active"));
      btn.classList.add("active");
      const m = btn.dataset.cam;
      if (m === "iso")     { cam.yaw = 0.62; cam.pitch = 0.28; cam.dist = 2.85; cam.target = [0, 0.92, 0.12]; }
      if (m === "front")   { cam.yaw = 0.0;  cam.pitch = 0.14; cam.dist = 2.75; cam.target = [0, 0.94, 0.10]; }
      if (m === "side")    { cam.yaw = 1.55; cam.pitch = 0.14; cam.dist = 2.75; cam.target = [0, 0.92, 0.12]; }
      if (m === "top")     { cam.yaw = 0.0;  cam.pitch = 1.42; cam.dist = 2.95; cam.target = [0, 0.90, 0.12]; }
      if (m === "watches") { cam.yaw = 0.45; cam.pitch = 0.24; cam.dist = 1.45; cam.target = [0, 1.05, 0.28]; }
    });
  });

  document.querySelectorAll("#chartModeTabs button").forEach(btn => {
    btn.addEventListener("click", () => {
      document.querySelectorAll("#chartModeTabs button").forEach(b => b.classList.remove("active"));
      btn.classList.add("active");
      chartMode = btn.dataset.mode;
    });
  });

  document.getElementById("btnExportCSV").addEventListener("click", () => {
    const qs = new URLSearchParams(currentPayload()).toString();
    window.location.href = `/api/export.csv?${qs}`;
  });
  document.getElementById("btnExportJSON").addEventListener("click", () => {
    if (!simData) return;
    const blob = new Blob([JSON.stringify(simData, null, 2)], { type: "application/json" });
    const a = document.createElement("a");
    a.href = URL.createObjectURL(blob);
    a.download = `openmotra_sim_${simData.exercise_id}_seed${seed}.json`;
    a.click();
  });

  // Orbit drag + wheel zoom + touch controls
  c3d.addEventListener("mousedown", e => { dragging = true; lastMouse = [e.clientX, e.clientY]; });
  window.addEventListener("mouseup", () => { dragging = false; });
  window.addEventListener("mousemove", e => {
    if (!dragging) return;
    const dx = e.clientX - lastMouse[0], dy = e.clientY - lastMouse[1];
    lastMouse = [e.clientX, e.clientY];
    cam.yaw -= dx * 0.008;
    cam.pitch = Math.max(-0.4, Math.min(1.48, cam.pitch + dy * 0.007));
  });
  c3d.addEventListener("wheel", e => {
    e.preventDefault();
    cam.dist = Math.max(1.0, Math.min(6.0, cam.dist * (1 + e.deltaY * 0.0012)));
  }, { passive: false });

  let touchPinchDist = null;
  c3d.addEventListener("touchstart", e => {
    if (e.touches.length === 1) {
      dragging = true;
      lastMouse = [e.touches[0].clientX, e.touches[0].clientY];
    } else if (e.touches.length === 2) {
      dragging = false;
      touchPinchDist = Math.hypot(e.touches[0].clientX - e.touches[1].clientX, e.touches[0].clientY - e.touches[1].clientY);
    }
  }, { passive: true });
  c3d.addEventListener("touchmove", e => {
    if (e.touches.length === 1 && dragging) {
      e.preventDefault();
      const dx = e.touches[0].clientX - lastMouse[0], dy = e.touches[0].clientY - lastMouse[1];
      lastMouse = [e.touches[0].clientX, e.touches[0].clientY];
      cam.yaw -= dx * 0.01;
      cam.pitch = Math.max(-0.4, Math.min(1.48, cam.pitch + dy * 0.008));
    } else if (e.touches.length === 2 && touchPinchDist) {
      e.preventDefault();
      const d = Math.hypot(e.touches[0].clientX - e.touches[1].clientX, e.touches[0].clientY - e.touches[1].clientY);
      cam.dist = Math.max(1.0, Math.min(6.0, cam.dist * (touchPinchDist / Math.max(10, d))));
      touchPinchDist = d;
    }
  }, { passive: false });
  c3d.addEventListener("touchend", () => { dragging = false; touchPinchDist = null; });

  let scrubbingChart = false;
  function scrubFromChartEvent(e) {
    if (!simData) return;
    const rect = cCharts.getBoundingClientRect();
    const padL = 56, padR = 14;
    const frac = Math.max(0, Math.min(1, (e.clientX - rect.left - padL) / (rect.width - padL - padR)));
    playFrame = frac * (simData.n_frames - 1);
    document.getElementById("scrub").value = Math.round(playFrame);
    updateReadout();
  }
  cCharts.addEventListener("mousedown", e => { scrubbingChart = true; scrubFromChartEvent(e); });
  window.addEventListener("mouseup", () => { scrubbingChart = false; });
  window.addEventListener("mousemove", e => { if (scrubbingChart) scrubFromChartEvent(e); });

  function scheduleSimulate(delay = 140) {
    clearTimeout(fetchTimer);
    fetchTimer = setTimeout(runSimulate, delay);
  }

  async function runSimulate() {
    const pill = document.getElementById("loadingPill");
    pill.style.display = "block";
    try {
      const resp = await fetch("/api/simulate", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(currentPayload()),
      });
      const data = await resp.json();
      if (data.error) throw new Error(data.error);
      simData = data;
      playFrame = Math.min(playFrame, simData.n_frames - 1);
      document.getElementById("scrub").max = Math.max(1, simData.n_frames - 1);
      renderEvalPanel();
      updateReadout();
    } catch (err) {
      console.error(err);
    } finally {
      pill.style.display = "none";
    }
  }

  function renderPredBars(elId, evalObj, color) {
    const el = document.getElementById(elId);
    el.replaceChildren();
    if (!evalObj || !evalObj.available || !evalObj.top3) {
      const msg = document.createElement("div");
      msg.style.color = "var(--muted)";
      msg.style.fontSize = "11px";
      msg.textContent = "Model unavailable";
      el.appendChild(msg);
      return;
    }
    evalObj.top3.forEach((p, idx) => {
      const row = document.createElement("div");
      row.className = "pred-row";

      const name = document.createElement("div");
      name.className = "pred-name";
      name.title = String(p.class_id);
      name.textContent = String(p.class_id);
      name.style.fontWeight = idx === 0 ? "700" : "400";
      name.style.color = idx === 0 ? "var(--text)" : "var(--muted)";

      const barBg = document.createElement("div");
      barBg.className = "pred-bar-bg";
      const bar = document.createElement("div");
      bar.className = "pred-bar";
      const pct = Math.max(0, Math.min(100, Number(p.prob) * 100));
      bar.style.width = `${pct.toFixed(1)}%`;
      bar.style.background = idx === 0 ? color : "#475569";
      barBg.appendChild(bar);

      const pctEl = document.createElement("div");
      pctEl.className = "pred-pct";
      pctEl.textContent = `${pct.toFixed(1)}%`;

      row.append(name, barBg, pctEl);
      el.appendChild(row);
    });
  }

  function renderEvalPanel() {
    if (!simData) return;
    const ev = simData.evaluation || {};
    applyModelVersionLabels(ev.model_version);
    document.getElementById("seedLabel").textContent = `seed ${simData.config.seed}`;
    document.getElementById("gtRepsBadge").textContent = `GT: ${simData.ground_truth_reps} reps`;

    const lv = ev.left_eval;
    const rv = ev.right_eval;
    document.getElementById("kpiRepL").textContent = lv && lv.available ? `${lv.predicted_reps_float.toFixed(1)} (${lv.predicted_reps_int})` : "--";
    document.getElementById("kpiRepR").textContent = rv && rv.available ? `${rv.predicted_reps_float.toFixed(1)} (${rv.predicted_reps_int})` : "--";

    renderPredBars("predsLeft", lv, "#22d3ee");
    renderPredBars("predsRight", rv, "#f59e0b");

    const sl = ev.sim_stats_left || {}, sr = ev.sim_stats_right || {}, rs = ev.real_stats || null;
    document.getElementById("realDsBadge").textContent = rs ? `${rs.dataset.toUpperCase()} (n=${rs.count})` : "No real match";

    const fmt3 = a => a ? a.map(x => Number(x).toFixed(2)).join(", ") : "-";
    const rows = [
      ["Grav μ (g)", fmt3(sl.grav_mean), fmt3(sr.grav_mean), rs ? fmt3(rs.grav_mean) : "-"],
      ["|Acc| RMS (g)", sl.acc_mag_rms != null ? sl.acc_mag_rms.toFixed(2) : "-", sr.acc_mag_rms != null ? sr.acc_mag_rms.toFixed(2) : "-", rs ? rs.acc_mag_rms.toFixed(2) : "-"],
      ["|Gyr| RMS (r/s)", sl.gyr_mag_rms != null ? sl.gyr_mag_rms.toFixed(2) : "-", sr.gyr_mag_rms != null ? sr.gyr_mag_rms.toFixed(2) : "-", rs ? rs.gyr_mag_rms.toFixed(2) : "-"],
    ];
    const tbody = document.querySelector("#simRealTable tbody");
    tbody.replaceChildren();
    for (const r of rows) {
      const tr = document.createElement("tr");
      r.forEach((cell, idx) => {
        const td = document.createElement("td");
        td.textContent = String(cell);
        if (idx === 0) td.style.color = "var(--muted)";
        if (idx === 3) { td.style.color = "var(--purple)"; td.style.fontWeight = "600"; }
        tr.appendChild(td);
      });
      tbody.appendChild(tr);
    }
  }

  function updateReadout() {
    if (!simData) return;
    const f = Math.min(simData.n_frames - 1, Math.max(0, Math.floor(playFrame)));
    const t = simData.timestamps[f] || 0;
    document.getElementById("timeReadout").textContent = `${t.toFixed(2)} / ${simData.duration_s.toFixed(2)} s`;
    document.getElementById("scrub").value = f;
  }

  function loop(now) {
    const dt = Math.min(0.1, (now - lastTs) / 1000);
    lastTs = now;
    if (playing && simData && simData.n_frames > 1) {
      playFrame += dt * simData.fs * playSpeed;
      if (playFrame >= simData.n_frames) playFrame = 0;
      updateReadout();
    }
    window.StudioRenderer3D.render(c3d, ctx3d, cam, simData, playFrame, { trailSeconds, trailBySpeed });
    window.StudioCharts.render(cCharts, ctxC, simData, playFrame, chartMode);
    requestAnimationFrame(loop);
  }

  function populateExerciseSelect(filterText = "") {
    const sel = document.getElementById("exerciseSelect");
    const prev = sel.value || "cable_v_handle_seated_row";
    const q = filterText.trim().toLowerCase();
    sel.replaceChildren();
    const filtered = q
      ? exercises.filter(e => e.name.toLowerCase().includes(q) || e.exercise_id.includes(q) || e.description.toLowerCase().includes(q))
      : exercises;
    document.getElementById("exCount").textContent = `${filtered.length}`;
    const groups = [
      ["flagship_mc", "Featured Machines, Cables & Forearms", e => e.flagship && e.category === "machine_cable"],
      ["flagship_fw", "Featured Free Weights & Bodyweight", e => e.flagship && (e.category === "free_weight" || e.category === "bodyweight")],
      ["neg", "Hard Negatives (Stretch, Walk, Phone, Rest)", e => e.category === "non_exercise"],
      ["catalog", "Full OpenMotra 700+ Catalog (Parametric)", e => !e.flagship && e.category !== "non_exercise"],
    ];
    for (const [, label, pred] of groups) {
      const items = filtered.filter(pred);
      if (!items.length) continue;
      const og = document.createElement("optgroup");
      og.label = `${label} (${items.length})`;
      items.forEach(e => {
        const opt = document.createElement("option");
        opt.value = e.exercise_id;
        opt.textContent = e.name + (e.real_dataset_match && e.flagship ? " ★" : "");
        og.appendChild(opt);
      });
      sel.appendChild(og);
    }
    if (filtered.some(e => e.exercise_id === prev)) sel.value = prev;
    else if (filtered.length) sel.value = filtered[0].exercise_id;
  }

  document.getElementById("exerciseSearch").addEventListener("input", e => populateExerciseSelect(e.target.value));

  async function init() {
    const res = await fetch("/api/exercises");
    const data = await res.json();
    exercises = data.exercises || [];
    if (data.model_version) applyModelVersionLabels(data.model_version);
    populateExerciseSelect("");
    const sel = document.getElementById("exerciseSelect");
    sel.value = "cable_v_handle_seated_row";
    const first = exercises.find(e => e.exercise_id === sel.value);
    if (first) {
      document.getElementById("exerciseDesc").textContent = first.description;
      document.getElementById("catBadge").textContent = first.category.replace("_", " / ");
    }
    await runSimulate();
    requestAnimationFrame(loop);
  }

  init();
})();
