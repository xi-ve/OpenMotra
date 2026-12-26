/* Right-Handed 3D Software Projection, Skeleton, Equipment & Dual Apple Watch Renderer */
window.StudioRenderer3D = (() => {
  function project(p, cam, W, H) {
    const cy = Math.cos(cam.yaw), sy = Math.sin(cam.yaw);
    const cp = Math.cos(cam.pitch), sp = Math.sin(cam.pitch);
    const ex = cam.target[0] + cam.dist * cp * sy;
    const ey = cam.target[1] + cam.dist * sp;
    const ez = cam.target[2] + cam.dist * cp * cy;

    let fx = cam.target[0] - ex, fy = cam.target[1] - ey, fz = cam.target[2] - ez;
    const fl = Math.hypot(fx, fy, fz) || 1;
    fx /= fl; fy /= fl; fz /= fl;

    let rx = -fz, ry = 0, rz = fx;
    const rl = Math.hypot(rx, ry, rz) || 1;
    rx /= rl; rz /= rl;

    const ux = ry * fz - rz * fy;
    const uy = rz * fx - rx * fz;
    const uz = rx * fy - ry * fx;

    const dx = p[0] - ex, dy = p[1] - ey, dz = p[2] - ez;
    const vx = dx * rx + dy * ry + dz * rz;
    const vy = dx * ux + dy * uy + dz * uz;
    const vz = dx * fx + dy * fy + dz * fz;
    if (vz < 0.08) return null;

    const fov = Math.min(W, H) * 0.92;
    return { x: W * 0.5 + (vx / vz) * fov, y: H * 0.5 - (vy / vz) * fov, z: vz, s: fov / vz };
  }

  function drawLine3D(ctx, cam, a, b, W, H, color, width, alpha = 1) {
    const pa = project(a, cam, W, H), pb = project(b, cam, W, H);
    if (!pa || !pb) return;
    ctx.save();
    ctx.globalAlpha = alpha;
    ctx.strokeStyle = color;
    ctx.lineWidth = width;
    ctx.lineCap = "round";
    ctx.beginPath();
    ctx.moveTo(pa.x, pa.y);
    ctx.lineTo(pb.x, pb.y);
    ctx.stroke();
    ctx.restore();
  }

  function drawEquipment3D(ctx, cam, eq, f, W, H) {
    if (!eq || eq.type === "none") return;
    if (eq.seat) {
      const [sx, sy, sz] = eq.seat;
      const hw = 0.22, hd = 0.22;
      const pts = [[sx - hw, sy, sz - hd], [sx + hw, sy, sz - hd], [sx + hw, sy, sz + hd], [sx - hw, sy, sz + hd]]
        .map(p => project(p, cam, W, H));
      if (pts.every(Boolean)) {
        ctx.fillStyle = "rgba(45,55,75,0.65)";
        ctx.strokeStyle = "rgba(148,163,184,0.35)";
        ctx.lineWidth = 1.5;
        ctx.beginPath();
        ctx.moveTo(pts[0].x, pts[0].y);
        pts.slice(1).forEach(q => ctx.lineTo(q.x, q.y));
        ctx.closePath();
        ctx.fill();
        ctx.stroke();
      }
      drawLine3D(ctx, cam, [sx, 0, sz], [sx, sy, sz], W, H, "#475569", 5, 0.8);
    }
    if (eq.backrest) {
      const [bx, by, bz] = eq.backrest;
      drawLine3D(ctx, cam, [bx, by - 0.24, bz], [bx, by + 0.24, bz], W, H, "#475569", 14, 0.55);
    }
    if (eq.type === "machine_levers") {
      drawLine3D(ctx, cam, eq.pivot_l, eq.handle_l[f], W, H, "#64748b", 3.5, 0.85);
      drawLine3D(ctx, cam, eq.pivot_r, eq.handle_r[f], W, H, "#64748b", 3.5, 0.85);
    } else if (eq.type === "cable_single") {
      const hl = eq.handle_l[f], hr = eq.handle_r[f];
      const mid = [(hl[0] + hr[0]) * 0.5, (hl[1] + hr[1]) * 0.5, (hl[2] + hr[2]) * 0.5];
      drawLine3D(ctx, cam, eq.pulley, mid, W, H, "#94a3b8", 2.2, 0.9);
      drawLine3D(ctx, cam, hl, hr, W, H, "#cbd5e1", 4, 0.95);
      drawLine3D(ctx, cam, [eq.pulley[0], 0, eq.pulley[2]], [eq.pulley[0], eq.pulley[1] + 0.4, eq.pulley[2]], W, H, "#334155", 6, 0.6);
    } else if (eq.type === "cable_bar") {
      const hl = eq.bar_l[f], hr = eq.bar_r[f];
      const mid = [(hl[0] + hr[0]) * 0.5, (hl[1] + hr[1]) * 0.5, (hl[2] + hr[2]) * 0.5];
      drawLine3D(ctx, cam, eq.pulley, mid, W, H, "#94a3b8", 2.0, 0.9);
      drawLine3D(ctx, cam, hl, hr, W, H, "#e2e8f0", 4.5, 0.95);
    } else if (eq.type === "preacher_bar") {
      drawLine3D(ctx, cam, eq.pad_top, eq.pad_bot, W, H, "#475569", 18, 0.55);
      drawLine3D(ctx, cam, eq.bar_l[f], eq.bar_r[f], W, H, "#e2e8f0", 5, 0.95);
    } else if (eq.type === "bench_barbell") {
      const by = eq.bench_y;
      drawLine3D(ctx, cam, [0, by, -0.65], [0, by, 0.35], W, H, "#334155", 16, 0.6);
      drawLine3D(ctx, cam, [0, 0, -0.52], [0, by, -0.52], W, H, "#475569", 5, 0.7);
      drawLine3D(ctx, cam, [0, 0, 0.25], [0, by, 0.25], W, H, "#475569", 5, 0.7);
      const bl = eq.bar_l[f], br = eq.bar_r[f];
      const extL = [bl[0] + 0.24, bl[1], bl[2]], extR = [br[0] - 0.24, br[1], br[2]];
      drawLine3D(ctx, cam, extL, extR, W, H, "#e2e8f0", 4.5, 0.95);
    } else if (eq.type === "cable_dual") {
      drawLine3D(ctx, cam, eq.pulley_l, eq.handle_l[f], W, H, "#94a3b8", 2.0, 0.9);
      drawLine3D(ctx, cam, eq.pulley_r, eq.handle_r[f], W, H, "#94a3b8", 2.0, 0.9);
      drawLine3D(ctx, cam, [eq.pulley_l[0], 0, eq.pulley_l[2]], [eq.pulley_l[0], eq.pulley_l[1] + 0.45, eq.pulley_l[2]], W, H, "#334155", 6, 0.6);
      drawLine3D(ctx, cam, [eq.pulley_r[0], 0, eq.pulley_r[2]], [eq.pulley_r[0], eq.pulley_r[1] + 0.45, eq.pulley_r[2]], W, H, "#334155", 6, 0.6);
    } else if (eq.type === "pullup_bar") {
      drawLine3D(ctx, cam, eq.bar_l, eq.bar_r, W, H, "#e2e8f0", 5, 0.95);
      drawLine3D(ctx, cam, [eq.bar_l[0], 0, eq.bar_l[2]], eq.bar_l, W, H, "#334155", 5, 0.6);
      drawLine3D(ctx, cam, [eq.bar_r[0], 0, eq.bar_r[2]], eq.bar_r, W, H, "#334155", 5, 0.6);
    } else if (eq.type === "kettlebell") {
      const p = project(eq.pos[f], cam, W, H);
      if (p) {
        ctx.fillStyle = "#475569";
        ctx.strokeStyle = "#cbd5e1";
        ctx.lineWidth = 2;
        ctx.beginPath();
        ctx.arc(p.x, p.y + 8, Math.max(8, 0.085 * p.s), 0, Math.PI * 2);
        ctx.fill();
        ctx.stroke();
      }
    } else if (eq.type === "barbell") {
      drawLine3D(ctx, cam, eq.bar_l[f], eq.bar_r[f], W, H, "#e2e8f0", 5, 0.95);
    } else if (eq.type === "dumbbells" || eq.type === "dumbbells_seated") {
      for (const hp of [eq.hand_l[f], eq.hand_r[f]]) {
        const p = project(hp, cam, W, H);
        if (p) {
          ctx.fillStyle = "#94a3b8";
          ctx.beginPath();
          ctx.arc(p.x, p.y, Math.max(4, 0.042 * p.s), 0, Math.PI * 2);
          ctx.fill();
        }
      }
    }
  }

  function drawWatch3D(ctx, cam, simData, watch, f, W, H, accentColor, label, opts) {
    const pos = watch.positions[f];
    const ax = watch.axes[f];
    const xVec = [ax[0][0], ax[1][0], ax[2][0]];
    const yVec = [ax[0][1], ax[1][1], ax[2][1]];
    const zVec = [ax[0][2], ax[1][2], ax[2][2]];

    const trailFrames = Math.max(4, Math.round(opts.trailSeconds * simData.fs));
    const startF = Math.max(0, f - trailFrames);
    for (let i = startF + 1; i <= f; i++) {
      const alpha = ((i - startF) / Math.max(1, f - startF)) ** 1.7;
      let col = accentColor;
      if (opts.trailBySpeed) {
        const spd = Math.min(1, (watch.speed[i] || 0) / 1.4);
        col = `rgb(${Math.round(34 + 220 * spd)},${Math.round(211 - 140 * spd)},${Math.round(238 - 190 * spd)})`;
      }
      drawLine3D(ctx, cam, watch.positions[i - 1], watch.positions[i], W, H, col, 1.5 + 3.2 * alpha, 0.12 + 0.85 * alpha);
    }

    const hx = 0.032, hy = 0.038;
    const corners = [[-hx, -hy], [hx, -hy], [hx, hy], [-hx, hy]]
      .map(([u, v]) => [
        pos[0] + u * xVec[0] + v * yVec[0] + 0.008 * zVec[0],
        pos[1] + u * xVec[1] + v * yVec[1] + 0.008 * zVec[1],
        pos[2] + u * xVec[2] + v * yVec[2] + 0.008 * zVec[2],
      ])
      .map(pt => project(pt, cam, W, H));

    if (corners.every(Boolean)) {
      ctx.save();
      ctx.fillStyle = "#090d16";
      ctx.strokeStyle = accentColor;
      ctx.lineWidth = 2.2;
      ctx.shadowColor = accentColor;
      ctx.shadowBlur = 10;
      ctx.beginPath();
      ctx.moveTo(corners[0].x, corners[0].y);
      for (let i = 1; i < 4; i++) ctx.lineTo(corners[i].x, corners[i].y);
      ctx.closePath();
      ctx.fill();
      ctx.stroke();
      ctx.restore();
    }

    const L = 0.12;
    drawLine3D(ctx, cam, pos, [pos[0] + L * xVec[0], pos[1] + L * xVec[1], pos[2] + L * xVec[2]], W, H, "#ef4444", 2.2, 0.95);
    drawLine3D(ctx, cam, pos, [pos[0] + L * yVec[0], pos[1] + L * yVec[1], pos[2] + L * yVec[2]], W, H, "#22c55e", 2.2, 0.95);
    drawLine3D(ctx, cam, pos, [pos[0] + L * zVec[0], pos[1] + L * zVec[1], pos[2] + L * zVec[2]], W, H, "#38bdf8", 2.2, 0.95);

    const p0 = project(pos, cam, W, H);
    if (p0) {
      ctx.font = "700 10.5px -apple-system, sans-serif";
      ctx.fillStyle = accentColor;
      ctx.fillText(label, p0.x + 9, p0.y - 8);
    }
  }

  function render(canvas, ctx, cam, simData, playFrame, opts) {
    const dpr = window.devicePixelRatio || 1;
    const W = canvas.clientWidth, H = canvas.clientHeight;
    if (canvas.width !== W * dpr || canvas.height !== H * dpr) {
      canvas.width = W * dpr;
      canvas.height = H * dpr;
    }
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    ctx.clearRect(0, 0, W, H);

    for (let i = -5; i <= 5; i++) {
      const g = i * 0.35;
      const col = i === 0 ? "rgba(99,102,241,0.32)" : "rgba(148,163,184,0.11)";
      drawLine3D(ctx, cam, [g, 0, -1.75], [g, 0, 1.75], W, H, col, 1, 1);
      drawLine3D(ctx, cam, [-1.75, 0, g], [1.75, 0, g], W, H, col, 1, 1);
    }

    if (!simData) return;
    const f = Math.min(simData.n_frames - 1, Math.max(0, Math.floor(playFrame)));
    const joints = simData.joints[f];

    drawEquipment3D(ctx, cam, simData.equipment, f, W, H);

    const segs = simData.bones.map(([a, b]) => {
      const pa = project(joints[a], cam, W, H), pb = project(joints[b], cam, W, H);
      const isLeftArm = (a >= 5 && a <= 8) && (b >= 5 && b <= 8);
      const isRightArm = (a >= 9 && a <= 12) && (b >= 9 && b <= 12);
      return {
        a, b, pa, pb,
        z: (pa && pb) ? (pa.z + pb.z) * 0.5 : 99,
        color: isLeftArm ? "#67e8f9" : (isRightArm ? "#fcd34d" : "#94a3b8"),
        width: (a <= 2 && b <= 2) ? 9 : (isLeftArm || isRightArm ? 6 : 6.5),
      };
    }).sort((u, v) => v.z - u.z);

    for (const s of segs) {
      if (!s.pa || !s.pb) continue;
      ctx.strokeStyle = s.color;
      ctx.lineWidth = s.width;
      ctx.lineCap = "round";
      ctx.beginPath();
      ctx.moveTo(s.pa.x, s.pa.y);
      ctx.lineTo(s.pb.x, s.pb.y);
      ctx.stroke();
    }

    for (let i = 0; i < joints.length; i++) {
      const p = project(joints[i], cam, W, H);
      if (!p) continue;
      const r = i === 4 ? Math.max(10, 0.105 * p.s) : (i === 7 || i === 11 ? 3.5 : 4.2);
      ctx.fillStyle = i === 4 ? "#cbd5e1" : (i >= 5 && i <= 8 ? "#22d3ee" : (i >= 9 && i <= 12 ? "#f59e0b" : "#e2e8f0"));
      ctx.beginPath();
      ctx.arc(p.x, p.y, r, 0, Math.PI * 2);
      ctx.fill();
    }

    drawWatch3D(ctx, cam, simData, simData.left_watch, f, W, H, "#22d3ee", "L Watch", opts);
    drawWatch3D(ctx, cam, simData, simData.right_watch, f, W, H, "#f59e0b", "R Watch", opts);

    const phase = simData.rep_phase[f] || 0;
    const doneReps = simData.rep_peaks_idx.filter(pk => pk <= f).length;
    ctx.fillStyle = "rgba(15,19,28,0.78)";
    ctx.strokeStyle = "rgba(38,46,64,0.9)";
    ctx.lineWidth = 1;
    ctx.beginPath();
    ctx.roundRect(12, 48, 162, 46, 8);
    ctx.fill();
    ctx.stroke();
    ctx.fillStyle = "#eef2f9";
    ctx.font = "700 13px -apple-system, sans-serif";
    ctx.fillText(`Rep ${doneReps} / ${simData.ground_truth_reps}`, 22, 68);
    ctx.fillStyle = "#8c98b0";
    ctx.font = "600 11px -apple-system, sans-serif";
    const armTag = simData.active_arms && simData.active_arms !== "both" ? ` · ${simData.active_arms.toUpperCase()}` : "";
    ctx.fillText(`Phase ${(phase * 100).toFixed(0)}% · ${simData.active_mask[f] > 0.5 ? "LIFTING" : "REST"}${armTag}`, 22, 85);
  }

  return { render };
})();
