/* Kiwari interactive module (木割) & proposal diff workbench */
(function () {
  const slider = document.getElementById("ken-slider");
  const readout = document.getElementById("ken-readout");
  const svg = document.getElementById("kiwari-plan-svg");
  const btnBase = document.getElementById("mode-base");
  const btnProp = document.getElementById("mode-proposal");
  const statusEl = document.getElementById("wb-status-text");
  const areaEl = document.getElementById("wb-area-text");

  if (slider && svg) {
    const lang = document.documentElement.lang === "ja" ? "ja" : "en";
    let showProposal = true;

    const codeLines = {
      param: document.getElementById("cl-param"),
      wallS: document.getElementById("cl-wall-s"),
      win1: document.getElementById("cl-win"),
      propWall: document.getElementById("cl-prop-wall"),
      propDoor: document.getElementById("cl-prop-door"),
      propRoom: document.getElementById("cl-prop-room"),
    };

    function render() {
      const ken = Number(slider.value);
      readout.textContent = ken + " mm";

      const totalW = ken * 4;
      const totalD = ken * 2.5;
      const winAt = Math.round(ken * 1.25);
      const studyW = ken;
      const ldkW = showProposal ? totalW - studyW : totalW;
      const innerD = totalD - 150;
      const ldkArea = ((ldkW - 150) * innerD / 1e6).toFixed(1);
      const studyArea = ((studyW - 150) * innerD / 1e6).toFixed(1);
      const grossArea = ((totalW * totalD) / 1e6).toFixed(1);

      if (codeLines.param) {
        codeLines.param.textContent =
          `param ken = ${ken} "${lang === "ja" ? "一間" : "one bay"}" min=1600 max=2100 step=10`;
      }
      if (codeLines.wallS) {
        codeLines.wallS.textContent =
          `wall  S  level=L1 from=(0,0) to=(ken*4,0) type=exterior  # ${totalW} mm`;
      }
      if (codeLines.win1) {
        codeLines.win1.textContent =
          `window WN1 in=S at=ken*1.25 width=2560 height=2100 sill=0  # at ${winAt}`;
      }

      [codeLines.propWall, codeLines.propDoor, codeLines.propRoom].forEach((el) => {
        if (!el) return;
        el.classList.toggle("is-hidden", !showProposal);
      });

      // Map millimetres into SVG viewBox (560 x 350)
      const scale = 0.052;
      const wPx = totalW * scale;
      const dPx = totalD * scale;
      const ox = (560 - wPx) / 2;
      const oy = (350 - dPx) / 2 + 6;
      const partX = ox + ken * scale;
      const winW = Math.min(2560 * scale, wPx * 0.44);
      const winCx = ox + (showProposal ? ken * 2.5 : ken * 1.25) * scale;
      const winX = Math.max(ox + 16, Math.min(ox + wPx - winW - 16, winCx - winW / 2));

      const dark = window.matchMedia && window.matchMedia("(prefers-color-scheme: dark)").matches;
      const ink = dark ? "#eef0f4" : "#1c2028";
      const muted = dark ? "#9aa3b2" : "#5c6270";
      const fillRoom = dark ? "rgba(255,255,255,0.03)" : "rgba(22,24,29,0.025)";
      const fillStudy = dark ? "rgba(76,212,131,0.12)" : "rgba(27,122,67,0.10)";
      const agent = dark ? "#f06d49" : "#d94826";
      const added = dark ? "#4cd483" : "#1b7a43";
      const human = dark ? "#5da0ff" : "#1b63cf";

      const ldkCenterX = showProposal ? (partX + ox + wPx) / 2 : ox + wPx / 2;
      const roomY = oy + dPx / 2;

      const doorY = oy + dPx * 0.56;
      const doorR = Math.min(800 * scale, dPx * 0.28);

      const labelLDK = lang === "ja" ? "LDK" : "Living / LDK";
      const labelStudy = lang === "ja" ? "書斎 (提案)" : "Study (proposed)";
      const dimTotal = `${totalW} mm  (ken × 4)`;
      const dimDepth = `${Math.round(totalD)} mm`;

      svg.innerHTML = `
        <g font-family="ui-monospace, SF Mono, Menlo, monospace">
          <!-- Structural grid lines X1, X2, X3 -->
          <line x1="${ox}" y1="${oy - 32}" x2="${ox}" y2="${oy + dPx + 24}" stroke="${muted}" stroke-opacity="0.28" stroke-dasharray="4 4"/>
          <line x1="${ox + wPx}" y1="${oy - 32}" x2="${ox + wPx}" y2="${oy + dPx + 24}" stroke="${muted}" stroke-opacity="0.28" stroke-dasharray="4 4"/>
          <circle cx="${ox}" cy="${oy - 42}" r="10" fill="none" stroke="${muted}" stroke-opacity="0.5"/>
          <text x="${ox}" y="${oy - 38.5}" text-anchor="middle" font-size="9" fill="${muted}">X1</text>
          <circle cx="${ox + wPx}" cy="${oy - 42}" r="10" fill="none" stroke="${muted}" stroke-opacity="0.5"/>
          <text x="${ox + wPx}" y="${oy - 38.5}" text-anchor="middle" font-size="9" fill="${muted}">X2</text>

          <!-- Room fills -->
          <rect x="${ox}" y="${oy}" width="${wPx}" height="${dPx}" fill="${fillRoom}"/>
          ${showProposal ? `<rect x="${ox}" y="${oy}" width="${partX - ox}" height="${dPx}" fill="${fillStudy}"/>` : ""}

          <!-- Exterior walls -->
          <rect x="${ox}" y="${oy}" width="${wPx}" height="${dPx}" fill="none" stroke="${ink}" stroke-width="6" stroke-linejoin="miter"/>

          <!-- South window WN1 -->
          <line x1="${winX}" y1="${oy + dPx}" x2="${winX + winW}" y2="${oy + dPx}" stroke="${dark ? "#1e222b" : "#fbfaf7"}" stroke-width="7"/>
          <line x1="${winX}" y1="${oy + dPx - 2}" x2="${winX + winW}" y2="${oy + dPx - 2}" stroke="${human}" stroke-width="2"/>
          <line x1="${winX}" y1="${oy + dPx + 2}" x2="${winX + winW}" y2="${oy + dPx + 2}" stroke="${human}" stroke-width="2"/>
          <text x="${winX + winW / 2}" y="${oy + dPx + 18}" text-anchor="middle" font-size="9.5" fill="${human}">WN1 2560</text>

          <!-- Proposed interior partition wall + swing door -->
          ${showProposal ? `
            <line x1="${partX}" y1="${oy + 3}" x2="${partX}" y2="${doorY - doorR / 2}" stroke="${agent}" stroke-width="4.5"/>
            <line x1="${partX}" y1="${doorY + doorR / 2}" x2="${partX}" y2="${oy + dPx - 3}" stroke="${agent}" stroke-width="4.5"/>
            <line x1="${partX}" y1="${doorY - doorR / 2}" x2="${partX + doorR}" y2="${doorY - doorR / 2}" stroke="${added}" stroke-width="2"/>
            <path d="M ${partX + doorR} ${doorY - doorR / 2} A ${doorR} ${doorR} 0 0 1 ${partX} ${doorY + doorR / 2}" fill="none" stroke="${added}" stroke-width="1.3" stroke-dasharray="3 2"/>
            <text x="${(ox + partX) / 2}" y="${roomY - 4}" text-anchor="middle" font-size="10.5" font-weight="700" fill="${added}">${labelStudy}</text>
            <text x="${(ox + partX) / 2}" y="${roomY + 13}" text-anchor="middle" font-size="10" fill="${added}">${studyArea} m²</text>
            <text x="${partX + 6}" y="${oy + 16}" font-size="9" font-weight="700" fill="${agent}">+P1</text>
          ` : ""}

          <!-- Main room label -->
          <text x="${ldkCenterX}" y="${roomY - 4}" text-anchor="middle" font-size="12" font-weight="700" fill="${ink}">${labelLDK}</text>
          <text x="${ldkCenterX}" y="${roomY + 14}" text-anchor="middle" font-size="10.5" fill="${muted}">${ldkArea} m²</text>

          <!-- Dimension line: width -->
          <line x1="${ox}" y1="${oy - 16}" x2="${ox + wPx}" y2="${oy - 16}" stroke="${muted}" stroke-width="1"/>
          <line x1="${ox}" y1="${oy - 20}" x2="${ox}" y2="${oy - 12}" stroke="${muted}" stroke-width="1"/>
          <line x1="${ox + wPx}" y1="${oy - 20}" x2="${ox + wPx}" y2="${oy - 12}" stroke="${muted}" stroke-width="1"/>
          <text x="${ox + wPx / 2}" y="${oy - 22}" text-anchor="middle" font-size="10" fill="${ink}">${dimTotal}</text>

          <!-- Dimension line: depth -->
          <line x1="${ox + wPx + 18}" y1="${oy}" x2="${ox + wPx + 18}" y2="${oy + dPx}" stroke="${muted}" stroke-width="1"/>
          <line x1="${ox + wPx + 14}" y1="${oy}" x2="${ox + wPx + 22}" y2="${oy}" stroke="${muted}" stroke-width="1"/>
          <line x1="${ox + wPx + 14}" y1="${oy + dPx}" x2="${ox + wPx + 22}" y2="${oy + dPx}" stroke="${muted}" stroke-width="1"/>
          <text x="${ox + wPx + 26}" y="${oy + dPx / 2 + 3}" font-size="9.5" fill="${muted}">${dimDepth}</text>
        </g>
      `;

      if (statusEl) {
        if (showProposal) {
          statusEl.className = "status-prop";
          statusEl.textContent = lang === "ja"
            ? "提案 P1 レビュー中: +壁 1  +扉 1  +部屋 1 · 検査 0 エラー"
            : "Proposal P1 ready: +1 wall  +1 door  +1 room · 0 check errors";
        } else {
          statusEl.className = "status-ok";
          statusEl.textContent = lang === "ja"
            ? "ベースモデル: 検査 34 項目クリア (0 エラー)"
            : "Base model: 34 checks passed (0 errors)";
        }
      }
      if (areaEl) {
        areaEl.textContent = lang === "ja"
          ? `延床 ${grossArea} m² · 柱間 ${ken} mm`
          : `Footprint ${grossArea} m² · Bay ${ken} mm`;
      }
    }

    slider.addEventListener("input", render);
    if (btnBase && btnProp) {
      btnBase.addEventListener("click", function () {
        showProposal = false;
        btnBase.setAttribute("aria-pressed", "true");
        btnProp.setAttribute("aria-pressed", "false");
        render();
      });
      btnProp.addEventListener("click", function () {
        showProposal = true;
        btnProp.setAttribute("aria-pressed", "true");
        btnBase.setAttribute("aria-pressed", "false");
        render();
      });
    }
    if (window.matchMedia) {
      window.matchMedia("(prefers-color-scheme: dark)").addEventListener("change", render);
    }
    render();
  }

  // Copy-to-clipboard buttons
  document.querySelectorAll("[data-copy]").forEach(function (btn) {
    btn.addEventListener("click", function () {
      const target = document.getElementById(btn.getAttribute("data-copy"));
      if (!target) return;
      const text = target.textContent.trim();
      const orig = btn.textContent;
      if (navigator.clipboard && navigator.clipboard.writeText) {
        navigator.clipboard.writeText(text).then(function () {
          btn.textContent = document.documentElement.lang === "ja" ? "コピー済" : "Copied";
          setTimeout(function () { btn.textContent = orig; }, 1600);
        });
      }
    });
  });
})();
