import { useCallback, useEffect, useRef, useState } from "react";
import { api, getStatus, setGpuMode, toHex, type Effect, type GpuMode, type Status } from "./api";
import { fmtDuration, getMetrics, type Metrics } from "./metrics";
import { COOL_C, HOT_C, MODE_LABELS, clamp } from "./effects";
import {
  applyResolvedTheme,
  getStoredMode,
  nextMode,
  resolveTheme,
  setStoredMode,
  watchSystemTheme,
  type ThemeMode,
} from "./theme";
import { AppsCard } from "./components/AppsCard";
import { RemoteDeskCard } from "./components/RemoteDeskCard";
import { BatteryCard } from "./components/BatteryCard";
import { FanRotor } from "./components/FanRotor";
import { KeyboardPreview } from "./components/KeyboardPreview";
import { NetworkCard } from "./components/NetworkCard";
import { PaletteEditor } from "./components/PaletteEditor";
import { Segmented } from "./components/Segmented";
import { Sparkline } from "./components/Sparkline";
import { StorageCard } from "./components/StorageCard";
import { SystemCard } from "./components/SystemCard";

const THEME_LABELS: Record<ThemeMode, string> = {
  dark: "Dark",
  light: "Light",
  auto: "Auto",
};

const PROFILES = [
  { value: 1, label: "Quiet", sub: "profile 1" },
  { value: 2, label: "Balanced", sub: "profile 2" },
  { value: 3, label: "Turbo", sub: "profile 3" },
  { value: 4, label: "Performance", sub: "profile 4" },
];

const MODE_OPTIONS = MODE_LABELS.map(({ mode, label }) => ({ value: mode, label }));

/** Poll cadence. These are sysfs reads; a second is cheap and keeps the
 *  rotors honest without the page feeling like a stale snapshot. */
const POLL_MS = 1000;
/** Metrics come off a precomputed snapshot, so the cost of asking is a
 *  dict lookup — but every answer re-renders two cards, and nothing there
 *  moves fast enough to be worth that twice a second. */
const METRICS_EVERY = 2;
/** ~3 minutes of history at POLL_MS / at the metrics cadence. */
const HISTORY = 180;
const CPU_HISTORY = 90;
const NET_HISTORY = 60;

const DEFAULT_EFFECT: Effect = {
  mode: "static",
  speed: 1,
  smooth: true,
  palette: ["#ff2828", "#2878ff", "#b428ff"],
};

function num(v: string | null): number | null {
  if (v == null) return null;
  const n = Number(v);
  return Number.isFinite(n) ? n : null;
}

export default function App() {
  const [status, setStatus] = useState<Status | null>(null);
  const [metrics, setMetrics] = useState<Metrics | null>(null);
  const [error, setError] = useState("");
  const [history, setHistory] = useState<number[]>([]);
  const [cpuHistory, setCpuHistory] = useState<number[]>([]);
  const [rateHistory, setRateHistory] = useState<number[]>([]);
  const [rxHistory, setRxHistory] = useState<number[]>([]);
  const [txHistory, setTxHistory] = useState<number[]>([]);

  // Local copies of the controls. Polling refreshes them from the server,
  // except while a control is being held (focused) or was touched in the
  // last moment — see `settled` below.
  const [color, setColor] = useState("#99c1f1");
  const [brightness, setBrightness] = useState(0);
  const [fan2Duty, setFan2Duty] = useState(0);
  const [effect, setEffect] = useState<Effect>(DEFAULT_EFFECT);

  // The colour the keys are showing this instant, sampled from the preview
  // and throttled to a few times a second. It tints the rotors, the meters
  // and the selected pills, so the panel wears the keyboard's colour rather
  // than just the little swatch.
  const [accent, setAccent] = useState("#5b8cff");
  const accentAt = useRef(0);

  // Light/dark/auto. The inline script in index.html already applied the
  // resolved theme before paint, so this just keeps it in sync going forward.
  const [themeMode, setThemeMode] = useState<ThemeMode>(getStoredMode);

  useEffect(() => {
    applyResolvedTheme(resolveTheme(themeMode));
    if (themeMode !== "auto") return;
    return watchSystemTheme(applyResolvedTheme);
  }, [themeMode]);

  const cycleTheme = () => {
    setThemeMode((m) => {
      const next = nextMode(m);
      setStoredMode(next);
      return next;
    });
  };

  const brightHeld = useRef(false);
  const fan2Held = useRef(false);
  const touched = useRef(0);

  // The panel slides sideways instead of scrolling down, so a plain mouse
  // wheel (which only reports deltaY) has to be translated into a horizontal
  // scroll or the columns past the screen edge are reachable only with
  // shift+wheel or a trackpad. A card that is itself scrollable — a short
  // window squeezes cards into their own scroll area — keeps the wheel until
  // it hits the end, so neither scroll fights the other. Needs a non-passive
  // listener: React's onWheel is passive and cannot preventDefault.
  const gridRef = useRef<HTMLDivElement>(null);
  useEffect(() => {
    const el = gridRef.current;
    if (!el) return;
    const onWheel = (e: WheelEvent) => {
      if (e.ctrlKey || Math.abs(e.deltaX) >= Math.abs(e.deltaY)) return;
      if (el.scrollWidth <= el.clientWidth) return;
      for (let n = e.target as HTMLElement | null; n && n !== el; n = n.parentElement) {
        if (n.scrollHeight <= n.clientHeight + 1) continue;
        const oy = getComputedStyle(n).overflowY;
        if (oy !== "auto" && oy !== "scroll") continue;
        const atTop = n.scrollTop <= 0;
        const atEnd = n.scrollTop + n.clientHeight >= n.scrollHeight - 1;
        if ((e.deltaY < 0 && !atTop) || (e.deltaY > 0 && !atEnd)) return;
      }
      // deltaMode: 0 pixels, 1 lines (Firefox wheels), 2 pages.
      const unit = e.deltaMode === 1 ? 40 : e.deltaMode === 2 ? el.clientWidth : 1;
      e.preventDefault();
      el.scrollBy({ left: e.deltaY * unit });
    };
    el.addEventListener("wheel", onWheel, { passive: false });
    return () => el.removeEventListener("wheel", onWheel);
  }, []);

  const timers = useRef<Record<string, ReturnType<typeof setTimeout>>>({});
  const debounce = (key: string, ms: number, fn: () => void) => {
    clearTimeout(timers.current[key]);
    timers.current[key] = setTimeout(fn, ms);
  };

  const fail = useCallback((e: unknown) => {
    setError(e instanceof Error ? e.message : String(e));
  }, []);

  const render = useCallback((s: Status) => {
    setStatus(s);
    setError("");
    if (s.fan.temp != null) {
      setHistory((h) => [...h, s.fan.temp as number].slice(-HISTORY));
    }
    // A local change is authoritative for a moment: without this the reply
    // to one POST and the next poll fight the slider the user is dragging.
    const settled = Date.now() - touched.current > 1500;
    if (settled) {
      if (s.kbd.color) setColor(toHex(s.kbd.color));
      if (!brightHeld.current) setBrightness(s.kbd.brightness);
      setEffect(s.kbd.effect);
      if (!fan2Held.current && s.fan.fan2.duty != null) {
        setFan2Duty(Number(s.fan.fan2.duty));
      }
    }
  }, []);

  const renderMetrics = useCallback((m: Metrics) => {
    setMetrics(m);
    if (m.cpu?.usage != null) {
      setCpuHistory((h) => [...h, (m.cpu?.usage as number) * 100].slice(-CPU_HISTORY));
    }
    const bat = m.power?.battery;
    if (bat) {
      setRateHistory((h) => [...h, bat.rate_w ?? 0].slice(-HISTORY));
    }
    if (m.net?.rx_bps != null && m.net?.tx_bps != null) {
      setRxHistory((h) => [...h, m.net?.rx_bps as number].slice(-NET_HISTORY));
      setTxHistory((h) => [...h, m.net?.tx_bps as number].slice(-NET_HISTORY));
    }
  }, []);

  useEffect(() => {
    // One timer for both endpoints. Asking for metrics is also what tells
    // the server someone is watching — it stops sampling a quarter-minute
    // after the last request — so the poll doubles as the keepalive, and a
    // hidden tab lets the sampler go back to sleep on its own.
    let tick = 0;
    const poll = () => {
      if (document.hidden) return;
      getStatus().then(render).catch(fail);
      if (tick % METRICS_EVERY === 0) getMetrics().then(renderMetrics).catch(fail);
      tick += 1;
    };
    poll();
    const id = setInterval(poll, POLL_MS);
    const onVisible = () => {
      tick = 0;
      poll();
    };
    document.addEventListener("visibilitychange", onVisible);
    return () => {
      clearInterval(id);
      document.removeEventListener("visibilitychange", onVisible);
    };
  }, [render, renderMetrics, fail]);

  // The server answers with the value it read back from sysfs, so what the
  // switch shows is what the card is set to, not what was asked for.
  const onGpuMode = useCallback(
    (mode: GpuMode) => {
      setGpuMode(mode)
        .then((r) =>
          setMetrics((m) =>
            m?.dgpu ? { ...m, dgpu: { ...m.dgpu, control: r.dgpu_control } } : m,
          ),
        )
        .catch(fail);
    },
    [fail],
  );

  const onFrame = useCallback((hex: string) => {
    const now = performance.now();
    if (now - accentAt.current < 250) return;
    accentAt.current = now;
    setAccent(hex);
  }, []);

  const postColor = (hex: string) => {
    touched.current = Date.now();
    setColor(hex);
    debounce("color", 120, () => {
      api<Status>("/api/kbd", { color: hex }).catch(fail);
    });
  };

  const postBrightness = (value: number) => {
    touched.current = Date.now();
    setBrightness(value);
    debounce("bright", 120, () => {
      api<Status>("/api/kbd", { brightness: value }).catch(fail);
    });
  };

  const postEffect = (patch: Partial<Effect>, ms = 0) => {
    touched.current = Date.now();
    setEffect({ ...effect, ...patch });
    // Keyed by which field changed, so dragging the speed slider cannot
    // cancel a still-pending mode switch.
    debounce(`effect:${Object.keys(patch).join()}`, ms, () => {
      api<Status>("/api/kbd/effect", patch).then(render).catch(fail);
    });
  };

  const postFan2 = (value: number) => {
    touched.current = Date.now();
    setFan2Duty(value);
    debounce("fan2", 200, () => {
      api<Status>("/api/fan", { fan2_duty: value }).catch(fail);
    });
  };

  const postProfile = (p: number) => {
    touched.current = Date.now();
    api<Status>("/api/fan", { profile: p }).then(render).catch(fail);
  };

  const postAuto = () => {
    api<Status>("/api/fan", { auto: true }).then(render).catch(fail);
  };

  const maxBrightness = status?.kbd.max_brightness ?? 255;
  const fan = status?.fan;
  const rpm1 = num(fan?.fan1.rpm ?? null);
  const rpm2 = num(fan?.fan2.rpm ?? null);
  const temp = fan?.temp ?? null;

  const hint = MODE_LABELS.find((m) => m.mode === effect.mode)?.hint ?? "";
  const showColor = effect.mode === "static" || effect.mode === "breathing";
  const showSpeed = effect.mode !== "static" && effect.mode !== "reactive";
  const watts = metrics?.power?.total;
  const bat = metrics?.power?.battery;
  const batLeft =
    bat?.status === "Discharging" && !bat.settling ? (bat.to_action ?? bat.to_empty) : null;

  return (
    <div className="page">
      <header className="head">
        <div className="brand">
          <span className="brand__dot" style={{ background: accent }} />
          <h1>acer-ec</h1>
          <span className={`pill${status?.available ? " is-ok" : ""}`}>
            {status ? (status.available ? "online" : "no EC") : "…"}
          </span>
        </div>
        <div className="head__side">
          {metrics?.cpu?.usage != null ? (
            <span className="head__stat">{Math.round(metrics.cpu.usage * 100)}% cpu</span>
          ) : null}
          {watts != null ? (
            <span className="head__stat">{clamp(watts, 0, 999).toFixed(1)} W</span>
          ) : null}
          {temp != null ? <span className="head__stat">{temp.toFixed(0)}°C</span> : null}
          {bat?.capacity != null ? (
            <span className="head__stat" title={bat.status ?? undefined}>
              {bat.status === "Charging" ? "⚡" : ""}
              {bat.capacity}%{batLeft != null ? ` · ${fmtDuration(batLeft, true)}` : ""}
            </span>
          ) : null}
          <button type="button" className="ghost" onClick={cycleTheme}>
            {THEME_LABELS[themeMode]}
          </button>
        </div>
      </header>

      {/* Sideways, column-first: the page never scrolls down. Each column
          holds at most two cards, grouped by what they are for — controls,
          monitoring, power — and sized so a pair fits one 1080p screen. What
          does not fit the width slides off to the right. */}
      <div className="grid" ref={gridRef}>
        <div className="col">
          <section className="card">
            <h2>Keyboard backlight</h2>
            <KeyboardPreview
              effect={effect}
              baseHex={color}
              brightness={maxBrightness ? brightness / maxBrightness : 0}
              temp={temp}
              onFrame={onFrame}
            />
            <Segmented
              label="Lighting mode"
              options={MODE_OPTIONS}
              value={effect.mode}
              accent={accent}
              onChange={(mode) => postEffect({ mode })}
            />
            <p className="hint">{hint}</p>

            {showColor ? (
              <div className="row">
                <label htmlFor="color">Colour</label>
                <input
                  type="color"
                  id="color"
                  value={color}
                  onChange={(e) => postColor(e.target.value)}
                />
                <span className="val">{status?.kbd.color || "—"}</span>
              </div>
            ) : null}

            {effect.mode === "palette" ? (
              <>
                <div className="row">
                  <label>Swatches</label>
                  <PaletteEditor
                    colors={effect.palette}
                    onChange={(palette) => postEffect({ palette }, 250)}
                  />
                </div>
                <div className="row">
                  <label>Transition</label>
                  <Segmented
                    label="Transition"
                    options={[
                      { value: "smooth", label: "Cross-fade" },
                      { value: "cut", label: "Hard cut" },
                    ]}
                    value={effect.smooth ? "smooth" : "cut"}
                    accent={accent}
                    onChange={(v) => postEffect({ smooth: v === "smooth" })}
                  />
                </div>
              </>
            ) : null}

            {effect.mode === "reactive" ? (
              <div className="row">
                <label>Range</label>
                <div className="ramp">
                  <span>{COOL_C}°C</span>
                  <i />
                  <span>{HOT_C}°C</span>
                </div>
              </div>
            ) : null}

            {showSpeed ? (
              <div className="row">
                <label htmlFor="speed">Speed</label>
                <input
                  type="range"
                  id="speed"
                  min={0.1}
                  max={5}
                  step={0.1}
                  value={effect.speed}
                  onChange={(e) => postEffect({ speed: Number(e.target.value) }, 150)}
                />
                <span className="val">{effect.speed.toFixed(1)}×</span>
              </div>
            ) : null}

            <div className="row">
              <label htmlFor="bright">
                {effect.mode === "breathing" ? "Peak" : "Brightness"}
              </label>
              <input
                type="range"
                id="bright"
                min={0}
                max={maxBrightness}
                value={brightness}
                onPointerDown={() => (brightHeld.current = true)}
                onPointerUp={() => (brightHeld.current = false)}
                onFocus={() => (brightHeld.current = true)}
                onBlur={() => (brightHeld.current = false)}
                onChange={(e) => postBrightness(Number(e.target.value))}
              />
              <span className="val">
                {brightness} / {maxBrightness}
              </span>
            </div>
          </section>

          <section className="card">
            <h2>Fans</h2>
            <div className="rotors">
              <FanRotor
                label="CPU"
                rpm={rpm1}
                duty={num(fan?.fan1.duty ?? null)}
                accent={accent}
              />
              <FanRotor
                label="GPU"
                rpm={rpm2}
                duty={num(fan?.fan2.duty ?? null)}
                accent={accent}
              />
            </div>

            <Segmented
              label="Fan profile"
              options={PROFILES}
              value={fan?.profile}
              accent={accent}
              onChange={postProfile}
            />
            <p className="hint">
              CPU duty is driven by the profile — only the GPU fan takes a
              manual duty here.
            </p>

            <div className="row">
              <label htmlFor="fan2">GPU duty</label>
              <input
                type="range"
                id="fan2"
                min={0}
                max={255}
                value={fan2Duty}
                onPointerDown={() => (fan2Held.current = true)}
                onPointerUp={() => (fan2Held.current = false)}
                onFocus={() => (fan2Held.current = true)}
                onBlur={() => (fan2Held.current = false)}
                onChange={(e) => postFan2(Number(e.target.value))}
              />
              <span className="val">{Math.round((fan2Duty / 255) * 100)}%</span>
              <button type="button" className="ghost" onClick={postAuto}>
                auto
              </button>
            </div>
          </section>
        </div>

        <div className="col">
          <SystemCard
            metrics={metrics}
            cpuHistory={cpuHistory}
            accent={accent}
            onGpuMode={onGpuMode}
          />
          {/* Was the foot of the Fans card. On its own it is short enough to
              sit under System, which is what lets Fans pair with Keyboard. */}
          <section className="card">
            <h2>EC temperature</h2>
            <div className="tempbox tempbox--solo">
              <div className="tempbox__head">
                <span className="k">Now</span>
                <span className="v">{temp != null ? `${temp.toFixed(0)} °C` : "—"}</span>
              </div>
              <Sparkline values={history} min={35} max={95} accent={accent} />
            </div>
          </section>
        </div>

        <div className="col">
          <BatteryCard battery={bat} rateHistory={rateHistory} accent={accent} />
          <AppsCard apps={metrics?.apps} ready={!!metrics?.ready} accent={accent} />
        </div>

        <div className="col">
          <RemoteDeskCard accent={accent} onError={fail} />
          <StorageCard disks={metrics?.storage} ready={!!metrics?.ready} accent={accent} />
          <NetworkCard
            net={metrics?.net}
            rxHistory={rxHistory}
            txHistory={txHistory}
            accent={accent}
          />
        </div>
      </div>

      {error ? <div className="err">{error}</div> : null}
    </div>
  );
}
