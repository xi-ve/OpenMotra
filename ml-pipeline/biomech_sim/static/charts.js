/* Synchronized 50 Hz IMU Waveform & Neural Rep-Density Chart Renderer */
window.StudioCharts = (() => {
  function render(canvas, ctx, simData, playFrame, chartMode) {
    const dpr = window.devicePixelRatio || 1;
    const W = canvas.clientWidth, H = canvas.clientHeight;
    if (canvas.width !== W * dpr || canvas.height !== H * dpr) {
      canvas.width = W * dpr;
      canvas.height = H * dpr;
    }
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    ctx.clearRect(0, 0, W, H);
    if (!simData) return;

    const padL = 56, padR = 14, padT = 8, padB = 18;
    const plotW = W - padL - padR;
    const availH = H - padT - padB;
    const panels = [
      { title: "Gravity (g)", ch: [6, 7, 8], ymin: -1.25, ymax: 1.25, h: availH * 0.28 },
      { title: "User Accel (g)", ch: [0, 1, 2], ymin: -1.1, ymax: 1.1, h: availH * 0.28 },
      { title: "Gyro (rad/s)", ch: [3, 4, 5], ymin: -4.2, ymax: 4.2, h: availH * 0.28 },
      { title: "Rep Density", ch: null, ymin: 0, ymax: 0.16, h: availH * 0.16 },
    ];

    const colors = ["#ef4444", "#22c55e", "#38bdf8"];
    const T = simData.n_frames;
    const fCur = Math.min(T - 1, Math.max(0, Math.floor(playFrame)));

    let primary = simData.left_watch.stream9;
    let secondary = null;
    let secLabel = "";
    if (chartMode === "right_raw") {
      primary = simData.right_watch.stream9;
    } else if (chartMode === "right_canon") {
      primary = simData.right_watch.canonical9;
    } else if (chartMode === "dual_overlay") {
      primary = simData.left_watch.canonical9;
      secondary = simData.right_watch.canonical9;
      secLabel = "Dashed = Right Watch (Canonical)";
    } else if (chartMode === "real_compare") {
      primary = simData.left_watch.canonical9;
      const rr = simData.evaluation && simData.evaluation.real_reference;
      if (rr && rr.stream9) {
        secondary = rr.stream9;
        secLabel = `Dashed = Real Human (${rr.dataset.toUpperCase()} · ${rr.subject} · ${rr.reps} reps)`;
      } else {
        secLabel = "No matching real dataset recording for this machine class";
      }
    }

    const ev = simData.evaluation || {};
    const leftEval = ev.left_eval;
    const rightEval = ev.right_eval;

    let yOff = padT;
    for (const p of panels) {
      const y0 = yOff + 2, ph = p.h - 6;
      ctx.fillStyle = "#121621";
      ctx.strokeStyle = "#222a3b";
      ctx.lineWidth = 1;
      ctx.fillRect(padL, y0, plotW, ph);
      ctx.strokeRect(padL, y0, plotW, ph);

      const yZero = y0 + ph * (1 - (0 - p.ymin) / (p.ymax - p.ymin));
      if (yZero > y0 && yZero < y0 + ph) {
        ctx.strokeStyle = "rgba(148,163,184,0.16)";
        ctx.beginPath();
        ctx.moveTo(padL, yZero);
        ctx.lineTo(padL + plotW, yZero);
        ctx.stroke();
      }

      ctx.save();
      ctx.strokeStyle = "rgba(245,158,11,0.34)";
      ctx.setLineDash([3, 3]);
      for (const pk of simData.rep_peaks_idx) {
        const px = padL + (pk / Math.max(1, T - 1)) * plotW;
        ctx.beginPath();
        ctx.moveTo(px, y0);
        ctx.lineTo(px, y0 + ph);
        ctx.stroke();
      }
      ctx.restore();

      const mapY = (val) => {
        const c = Math.max(p.ymin, Math.min(p.ymax, val));
        return y0 + ph * (1 - (c - p.ymin) / (p.ymax - p.ymin));
      };

      if (p.ch) {
        if (secondary) {
          const Ts = secondary[0].length;
          ctx.save();
          ctx.globalAlpha = 0.45;
          ctx.setLineDash([4, 3]);
          ctx.lineWidth = 1.3;
          p.ch.forEach((ci, k) => {
            ctx.strokeStyle = colors[k];
            ctx.beginPath();
            for (let i = 0; i < Ts; i++) {
              const x = padL + (i / Math.max(1, Ts - 1)) * plotW;
              const y = mapY(secondary[ci][i]);
              if (i === 0) ctx.moveTo(x, y); else ctx.lineTo(x, y);
            }
            ctx.stroke();
          });
          ctx.restore();
        }
        ctx.lineWidth = 1.5;
        p.ch.forEach((ci, k) => {
          ctx.strokeStyle = colors[k];
          ctx.beginPath();
          for (let i = 0; i < T; i++) {
            const x = padL + (i / Math.max(1, T - 1)) * plotW;
            const y = mapY(primary[ci][i]);
            if (i === 0) ctx.moveTo(x, y); else ctx.lineTo(x, y);
          }
          ctx.stroke();
        });
      } else {
        const activeEval = chartMode.startsWith("right") ? rightEval : leftEval;
        const dens = (activeEval && activeEval.density_curve) || [];
        if (dens.length) {
          ctx.fillStyle = "rgba(168,85,247,0.22)";
          ctx.strokeStyle = "#a855f7";
          ctx.lineWidth = 1.6;
          ctx.beginPath();
          ctx.moveTo(padL, y0 + ph);
          for (let i = 0; i < dens.length; i++) {
            const x = padL + (i / Math.max(1, T - 1)) * plotW;
            ctx.lineTo(x, mapY(dens[i]));
          }
          ctx.lineTo(padL + plotW, y0 + ph);
          ctx.closePath();
          ctx.fill();
          ctx.stroke();
        }
      }

      const pxCur = padL + (fCur / Math.max(1, T - 1)) * plotW;
      ctx.strokeStyle = "#ffffff";
      ctx.lineWidth = 1.4;
      ctx.beginPath();
      ctx.moveTo(pxCur, y0);
      ctx.lineTo(pxCur, y0 + ph);
      ctx.stroke();

      ctx.fillStyle = "#8c98b0";
      ctx.font = "600 10px -apple-system, sans-serif";
      ctx.fillText(p.title, padL + 7, y0 + 13);
      ctx.textAlign = "right";
      ctx.fillText(p.ymax.toFixed(1), padL - 6, y0 + 10);
      ctx.fillText(p.ymin.toFixed(1), padL - 6, y0 + ph - 2);
      ctx.textAlign = "left";

      if (secLabel && p === panels[0]) {
        ctx.fillStyle = "#c084fc";
        ctx.font = "600 10.5px -apple-system, sans-serif";
        ctx.textAlign = "right";
        ctx.fillText(secLabel, padL + plotW - 8, y0 + 13);
        ctx.textAlign = "left";
      }

      yOff += p.h;
    }

    ctx.fillStyle = "#64748b";
    ctx.font = "600 10px -apple-system, sans-serif";
    for (let k = 0; k <= 6; k++) {
      const frac = k / 6;
      const x = padL + frac * plotW;
      ctx.fillText(`${(frac * simData.duration_s).toFixed(1)}s`, x - 10, H - 4);
    }
  }

  return { render };
})();
