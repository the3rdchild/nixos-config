import { useCallback, useEffect, useRef, useState } from "react";
import { fmtBytes, fmtRate, type NetInfo } from "../metrics";

// Live uplink In/Out from /proc/net/dev paired with an on-demand connection
// tester against Cloudflare's public speedtest edge (speed.cloudflare.com).
//
// The test runs directly in the browser over CORS rather than through the
// Python daemon: that keeps acer-ec-web.service free of outbound internet
// state, while the real frames still traverse the host's active NIC and show
// up live on the In/Out sparkline above it.

export interface NetworkCardProps {
  net: NetInfo | undefined;
  /** Live rx bytes/s history, oldest first. */
  rxHistory: number[];
  /** Live tx bytes/s history, oldest first. */
  txHistory: number[];
  accent: string;
}

type TestPhase = "idle" | "ping" | "down" | "up" | "done" | "stopped" | "error";

interface TestState {
  phase: TestPhase;
  progress: number;
  liveMbps: number | null;
  downMbps: number | null;
  upMbps: number | null;
  pingMs: number | null;
  jitterMs: number | null;
  loadedPingMs: number | null;
  colo: string | null;
  error?: string;
}

const INITIAL_TEST: TestState = {
  phase: "idle",
  progress: 0,
  liveMbps: null,
  downMbps: null,
  upMbps: null,
  pingMs: null,
  jitterMs: null,
  loadedPingMs: null,
  colo: null,
};

const CF_DOWN = "https://speed.cloudflare.com/__down";
const CF_UP = "https://speed.cloudflare.com/__up";
const SPARK_W = 200;
const SPARK_H = 40;

function fmtMbps(v: number | null): string {
  if (v == null || !Number.isFinite(v)) return "—";
  if (v >= 100) return v.toFixed(0);
  if (v >= 10) return v.toFixed(1);
  return v.toFixed(2);
}

function median(xs: number[]): number {
  const s = [...xs].sort((a, b) => a - b);
  const m = Math.floor(s.length / 2);
  return s.length % 2 ? s[m] : (s[m - 1] + s[m]) / 2;
}

function jitterOf(xs: number[]): number {
  if (xs.length < 2) return 0;
  let sum = 0;
  for (let i = 1; i < xs.length; i += 1) sum += Math.abs(xs[i] - xs[i - 1]);
  return sum / (xs.length - 1);
}

function workerDurMs(res: Response): number {
  const st = res.headers.get("server-timing") ?? "";
  const m = /cfSpeedWorker;dur=([\d.]+)/.exec(st);
  return m ? Number(m[1]) || 0 : 0;
}

function linkSummary(net: NetInfo | undefined): string {
  if (!net) return "…";
  if (!net.up || !net.iface) return "Offline";
  if (net.rssi_dbm != null) return `${net.iface} · ${net.rssi_dbm} dBm`;
  if (net.link_mbps != null) {
    const spd = net.link_mbps >= 1000 ? `${(net.link_mbps / 1000).toFixed(net.link_mbps % 1000 ? 1 : 0)} Gbps` : `${net.link_mbps} Mbps`;
    return `${net.iface} · ${spd}`;
  }
  return net.kind ? `${net.iface} · ${net.kind}` : net.iface;
}

function DualSparkline({
  rx,
  tx,
  ceil,
  accent,
}: {
  rx: number[];
  tx: number[];
  ceil: number;
  accent: string;
}) {
  const n = Math.min(rx.length, tx.length);
  if (n < 2) return <div className="spark net-spark spark--empty" />;

  const rxSlice = rx.slice(-n);
  const txSlice = tx.slice(-n);
  const step = SPARK_W / (n - 1);
  const toPts = (arr: number[]) =>
    arr.map((v, i) => {
      const clamped = Math.min(ceil, Math.max(0, v));
      const y = SPARK_H - (clamped / ceil) * (SPARK_H - 5) - 2.5;
      return `${(i * step).toFixed(1)},${y.toFixed(1)}`;
    });

  const rxPts = toPts(rxSlice);
  const txPts = toPts(txSlice);

  return (
    <svg
      className="spark net-spark"
      viewBox={`0 0 ${SPARK_W} ${SPARK_H}`}
      preserveAspectRatio="none"
      style={{ color: accent }}
      aria-hidden="true"
    >
      <path className="spark__area" d={`M0,${SPARK_H} L${rxPts.join(" L")} L${SPARK_W},${SPARK_H} Z`} />
      <polyline className="spark__line spark__line--out" points={txPts.join(" ")} />
      <polyline className="spark__line" points={rxPts.join(" ")} />
    </svg>
  );
}

export function NetworkCard({ net, rxHistory, txHistory, accent }: NetworkCardProps) {
  const [test, setTest] = useState<TestState>(INITIAL_TEST);
  const abortRef = useRef<AbortController | null>(null);

  useEffect(() => () => abortRef.current?.abort(), []);

  const stopTest = useCallback(() => {
    abortRef.current?.abort();
    abortRef.current = null;
    setTest((prev) => ({
      ...prev,
      phase: prev.downMbps != null ? "done" : "stopped",
      progress: 0,
    }));
  }, []);

  const startTest = useCallback(async () => {
    abortRef.current?.abort();
    const ctrl = new AbortController();
    abortRef.current = ctrl;
    const { signal } = ctrl;

    setTest({
      ...INITIAL_TEST,
      phase: "ping",
      progress: 0.04,
    });

    const probeOnce = async (tag: string, sig: AbortSignal): Promise<{ rtt: number; colo: string | null }> => {
      const t0 = performance.now();
      const res = await fetch(`${CF_DOWN}?bytes=0&${tag}=${Date.now()}-${Math.random()}`, {
        cache: "no-store",
        signal: sig,
      });
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      await res.arrayBuffer();
      const rtt = Math.max(1, performance.now() - t0 - workerDurMs(res));
      return { rtt, colo: res.headers.get("cf-meta-colo") };
    };

    try {
      // 1. Warm up TCP + TLS, then take 6 unloaded RTT samples.
      const warm = await probeOnce("w", signal);
      let colo = warm.colo;
      const rtts: number[] = [];
      for (let i = 0; i < 6; i += 1) {
        const p = await probeOnce(`p${i}`, signal);
        if (!colo && p.colo) colo = p.colo;
        rtts.push(p.rtt);
        setTest((s) => ({ ...s, colo, progress: 0.04 + ((i + 1) / 6) * 0.14 }));
      }
      const pingMs = Math.round(median(rtts));
      const jitterMs = Math.round(jitterOf(rtts));
      setTest((s) => ({ ...s, phase: "down", colo, pingMs, jitterMs, progress: 0.18, liveMbps: 0 }));

      // 2. Streaming download (~4.0 s, 2 parallel streams) + loaded ping mid-burst.
      const dlDur = 4000;
      const ramp = 350;
      const dlCtrl = new AbortController();
      const abortLink = () => dlCtrl.abort();
      signal.addEventListener("abort", abortLink, { once: true });

      let totalDl = 0;
      let steadyDl = 0;
      const dlStart = performance.now();
      let loadedPingMs: number | null = null;

      const dlWorker = async (idx: number) => {
        while (!dlCtrl.signal.aborted && performance.now() - dlStart < dlDur) {
          try {
            const res = await fetch(`${CF_DOWN}?bytes=25000000&s=${idx}-${Date.now()}`, {
              cache: "no-store",
              signal: dlCtrl.signal,
            });
            if (!res.ok || !res.body) break;
            const c = res.headers.get("cf-meta-colo");
            if (c && !colo) colo = c;
            const reader = res.body.getReader();
            while (true) {
              const { done, value } = await reader.read();
              if (done) break;
              if (value) {
                totalDl += value.byteLength;
                if (performance.now() - dlStart >= ramp) steadyDl += value.byteLength;
              }
              if (performance.now() - dlStart >= dlDur) {
                dlCtrl.abort();
                break;
              }
            }
          } catch (e) {
            if (dlCtrl.signal.aborted) break;
            throw e;
          }
        }
      };

      const loadedProbe = (async () => {
        await new Promise((r) => setTimeout(r, 1400));
        if (signal.aborted || dlCtrl.signal.aborted) return;
        const lr: number[] = [];
        for (let i = 0; i < 3; i += 1) {
          if (signal.aborted || dlCtrl.signal.aborted) break;
          try {
            const p = await probeOnce(`lp${i}`, dlCtrl.signal);
            lr.push(p.rtt);
          } catch {
            break;
          }
        }
        if (lr.length) loadedPingMs = Math.round(median(lr));
      })();

      const dlTicker = setInterval(() => {
        const elapsed = performance.now() - dlStart;
        const steadyElapsed = elapsed - ramp;
        const mbps =
          steadyElapsed > 250 && steadyDl > 0
            ? (steadyDl * 8) / (steadyElapsed / 1000) / 1e6
            : elapsed > 60
              ? (totalDl * 8) / (elapsed / 1000) / 1e6
              : 0;
        const frac = Math.min(1, elapsed / dlDur);
        setTest((s) => ({
          ...s,
          colo: colo ?? s.colo,
          liveMbps: mbps,
          loadedPingMs: loadedPingMs ?? s.loadedPingMs,
          progress: 0.18 + frac * 0.44,
        }));
      }, 120);

      const dlTimer = setTimeout(() => dlCtrl.abort(), dlDur);
      try {
        await Promise.all([dlWorker(0), dlWorker(1), loadedProbe]);
      } finally {
        clearTimeout(dlTimer);
        clearInterval(dlTicker);
        signal.removeEventListener("abort", abortLink);
      }
      if (signal.aborted) return;

      const dlEnd = performance.now() - dlStart;
      const dlSteadySec = Math.max(0.2, (dlEnd - ramp) / 1000);
      const downMbps =
        steadyDl > 0
          ? (steadyDl * 8) / dlSteadySec / 1e6
          : dlEnd > 0
            ? (totalDl * 8) / (dlEnd / 1000) / 1e6
            : 0;

      setTest((s) => ({
        ...s,
        phase: "up",
        colo: colo ?? s.colo,
        downMbps,
        loadedPingMs,
        liveMbps: 0,
        progress: 0.62,
      }));

      // 3. Chunked upload (~3.3 s, 2 parallel workers).
      const upDur = 3300;
      const upRamp = 300;
      const chunkBytes = downMbps > 80 ? 1048576 : downMbps > 20 ? 524288 : 262144;
      const payload = new Uint8Array(chunkBytes);
      const upCtrl = new AbortController();
      const upAbortLink = () => upCtrl.abort();
      signal.addEventListener("abort", upAbortLink, { once: true });

      let totalUp = 0;
      let steadyUp = 0;
      const upStart = performance.now();

      const upWorker = async (idx: number) => {
        while (!upCtrl.signal.aborted && performance.now() - upStart < upDur) {
          try {
            const res = await fetch(`${CF_UP}?u=${idx}-${Date.now()}`, {
              method: "POST",
              body: payload,
              cache: "no-store",
              signal: upCtrl.signal,
            });
            if (!res.ok) break;
            const c = res.headers.get("cf-meta-colo");
            if (c && !colo) colo = c;
            await res.arrayBuffer();
            totalUp += chunkBytes;
            if (performance.now() - upStart >= upRamp) steadyUp += chunkBytes;
          } catch (e) {
            if (upCtrl.signal.aborted) break;
            throw e;
          }
        }
      };

      const upTicker = setInterval(() => {
        const elapsed = performance.now() - upStart;
        const steadyElapsed = elapsed - upRamp;
        const mbps =
          steadyElapsed > 250 && steadyUp > 0
            ? (steadyUp * 8) / (steadyElapsed / 1000) / 1e6
            : elapsed > 80 && totalUp > 0
              ? (totalUp * 8) / (elapsed / 1000) / 1e6
              : null;
        const frac = Math.min(1, elapsed / upDur);
        setTest((s) => ({
          ...s,
          liveMbps: mbps ?? s.liveMbps,
          progress: 0.62 + frac * 0.36,
        }));
      }, 120);

      const upTimer = setTimeout(() => upCtrl.abort(), upDur);
      try {
        await Promise.all([upWorker(0), upWorker(1)]);
      } finally {
        clearTimeout(upTimer);
        clearInterval(upTicker);
        signal.removeEventListener("abort", upAbortLink);
      }
      if (signal.aborted) return;

      const upEnd = performance.now() - upStart;
      const upSteadySec = Math.max(0.2, (upEnd - upRamp) / 1000);
      const upMbps =
        steadyUp > 0
          ? (steadyUp * 8) / upSteadySec / 1e6
          : upEnd > 0
            ? (totalUp * 8) / (upEnd / 1000) / 1e6
            : 0;

      setTest((s) => ({
        ...s,
        phase: "done",
        colo: colo ?? s.colo,
        upMbps,
        liveMbps: downMbps,
        progress: 1,
      }));
    } catch (e) {
      if (signal.aborted) return;
      setTest((s) => ({
        ...s,
        phase: "error",
        progress: 0,
        error: e instanceof Error ? e.message : "Could not reach speed.cloudflare.com",
      }));
    }
  }, []);

  const running = test.phase === "ping" || test.phase === "down" || test.phase === "up";
  const peak = Math.max(16384, ...rxHistory, ...txHistory);
  const ceil = peak * 1.1;
  const bloated =
    test.loadedPingMs != null && test.pingMs != null && test.loadedPingMs - test.pingMs > 60;

  return (
    <section className="card net-card">
      <div className="net-head">
        <div className="net-head__left">
          <h2>Network</h2>
          <span className={`pill${net?.up ? " is-ok" : ""}`}>{linkSummary(net)}</span>
          {net?.vpn ? <span className="pill">{net.vpn}</span> : null}
        </div>
        <button
          type="button"
          className="ghost net-btn"
          onClick={running ? stopTest : startTest}
          disabled={net != null && !net.up && !running}
        >
          {running ? "Stop" : test.phase === "done" ? "Retest" : "Test speed"}
        </button>
      </div>

      <div className="net-rates">
        <div className="net-rate">
          <span className="net-swatch net-swatch--in" style={{ background: accent }} />
          <span className="net-rate__k">In</span>
          <span className="net-rate__v">{fmtRate(net?.rx_bps)}</span>
        </div>
        <div className="net-rate">
          <span className="net-swatch net-swatch--out" />
          <span className="net-rate__k">Out</span>
          <span className="net-rate__v">{fmtRate(net?.tx_bps)}</span>
        </div>
        <span className="net-ceil" title="Sparkline ceiling (auto-scaled)">
          max {fmtRate(peak)}
        </span>
      </div>

      <DualSparkline rx={rxHistory} tx={txHistory} ceil={ceil} accent={accent} />

      <div className="net-tester">
        {running ? (
          <>
            <div className="net-tester__main">
              <div className="net-hero">
                <span className="net-hero__num">
                  {test.phase === "ping" ? (test.pingMs ?? "…") : fmtMbps(test.liveMbps)}
                </span>
                <span className="net-hero__unit">
                  {test.phase === "ping"
                    ? "ms ping"
                    : test.phase === "down"
                      ? "Mbps down"
                      : "Mbps up"}
                </span>
              </div>
              <span className="net-tester__tag">
                {test.phase === "ping"
                  ? "Latency…"
                  : test.phase === "down"
                    ? `Download${test.colo ? ` · ${test.colo}` : ""}`
                    : `Upload${test.colo ? ` · ${test.colo}` : ""}`}
              </span>
            </div>
            <div className="net-tester__sub">
              <span>{test.pingMs != null ? `Ping ${test.pingMs} ms` : "Cloudflare edge"}</span>
              {test.downMbps != null ? <span>↓ {fmtMbps(test.downMbps)} Mbps</span> : null}
              {test.loadedPingMs != null ? <span>Loaded {test.loadedPingMs} ms</span> : null}
            </div>
            <div className="net-prog" style={{ color: accent }}>
              <i style={{ width: `${Math.round(test.progress * 100)}%` }} />
            </div>
          </>
        ) : test.phase === "done" ? (
          <>
            <div className="net-tester__main">
              <div className="net-results">
                <span className="net-hero">
                  <span className="net-hero__num">{fmtMbps(test.downMbps)}</span>
                  <span className="net-hero__unit">Mbps ↓</span>
                </span>
                {test.upMbps != null ? (
                  <span className="net-up-res">
                    <strong>{fmtMbps(test.upMbps)}</strong>
                    <small>Mbps ↑</small>
                  </span>
                ) : null}
              </div>
              {test.colo ? <span className="pill net-colo">{test.colo}</span> : null}
            </div>
            <div className="net-tester__sub">
              <span>
                Ping {test.pingMs ?? "—"} ms
                {test.jitterMs != null ? ` (±${test.jitterMs})` : ""}
              </span>
              {test.loadedPingMs != null ? (
                <span className={bloated ? "is-warn" : ""}>Loaded {test.loadedPingMs} ms</span>
              ) : null}
            </div>
          </>
        ) : (
          <>
            <div className="net-tester__main">
              <span className="net-idle__title">
                {test.phase === "error"
                  ? "Speed test failed"
                  : test.phase === "stopped"
                    ? "Test stopped"
                    : "Speed test"}
              </span>
              {net?.rx_total != null && net?.tx_total != null ? (
                <span className="net-totals" title="Total traffic on this interface since boot">
                  ↓ {fmtBytes(net.rx_total)} · ↑ {fmtBytes(net.tx_total)}
                </span>
              ) : null}
            </div>
            <div className={`net-tester__sub${test.phase === "error" ? " is-crit" : ""}`}>
              <span>
                {test.phase === "error"
                  ? test.error || "Could not reach speed.cloudflare.com"
                  : "Cloudflare edge · download, upload & loaded latency"}
              </span>
            </div>
          </>
        )}
      </div>
    </section>
  );
}
