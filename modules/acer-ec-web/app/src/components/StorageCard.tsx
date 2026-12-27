import { fmtBytes, fmtRate, type StorageDisk, type StorageVolume } from "../metrics";

// Mounted storage grouped by physical block device.
//
// Each volume gets its own 360° ring because capacity pressure lives on a
// filesystem, not on the whole drive: a 98%-full ext4 root next to a half-free
// shared NTFS partition averages out to "fine" if combined, right up until
// nixos-rebuild hits ENOSPC. Throughput and temperature belong to the drive
// hardware, so they sit once on the disk header above its partitions.

export interface StorageCardProps {
  disks: StorageDisk[] | undefined;
  ready: boolean;
  accent: string;
}

const WARN = "#f0b35a";
const CRIT = "#e06c75";

function volumeHeading(v: StorageVolume): { title: string; sub: string } {
  if (v.mount.startsWith("/run/media/")) {
    const tail = v.mount.split("/").filter(Boolean).pop() ?? v.mount;
    const title = v.label || tail;
    return { title, sub: `${v.mount} · ${v.dev}` };
  }
  const parts = [v.label, v.dev].filter(Boolean);
  return { title: v.mount, sub: parts.join(" · ") };
}

function VolumeRow({ v, accent }: { v: StorageVolume; accent: string }) {
  const pct = Math.max(0, Math.min(1, v.usage)) * 100;
  const level = v.usage >= 0.92 ? "crit" : v.usage >= 0.82 ? "warn" : "normal";
  const ringColor = level === "crit" ? CRIT : level === "warn" ? WARN : accent;
  const { title, sub } = volumeHeading(v);

  return (
    <div className="vol">
      <div className="vol__dial" style={{ color: ringColor }}>
        <svg
          viewBox="0 0 64 64"
          role="img"
          aria-label={`${title}: ${Math.round(pct)}% used, ${fmtBytes(v.avail)} free`}
        >
          <circle className="vol__track" cx="32" cy="32" r="26.5" />
          <circle
            className="vol__arc"
            cx="32"
            cy="32"
            r="26.5"
            pathLength={100}
            strokeDasharray={`${pct.toFixed(1)} 100`}
            transform="rotate(-90 32 32)"
          />
        </svg>
        <span className="vol__pct">
          {Math.round(pct)}
          <small>%</small>
        </span>
      </div>

      <div className="vol__body">
        <div className="vol__top">
          <div className="vol__title-wrap">
            <span className="vol__title" title={v.mount}>
              {title}
            </span>
            <span className="vol__fs">{v.fstype}</span>
          </div>
          <span className={`vol__free${level === "crit" ? " is-crit" : level === "warn" ? " is-warn" : ""}`}>
            {fmtBytes(v.avail)} free
          </span>
        </div>
        <div className="vol__nums">
          {fmtBytes(v.used)} / {fmtBytes(v.total)} used
        </div>
        <div className="vol__sub" title={sub}>
          {sub}
        </div>
      </div>
    </div>
  );
}

export function StorageCard({ disks, ready, accent }: StorageCardProps) {
  return (
    <section className="card storage-card">
      <h2>Storage</h2>
      {!disks ? (
        <p className="hint">Sampling…</p>
      ) : disks.length === 0 ? (
        <p className="hint">{ready ? "No mounted block volumes." : "Sampling…"}</p>
      ) : (
        <div className="disks">
          {disks.map((d) => {
            const ioBusy = (d.read_bps ?? 0) >= 512 || (d.write_bps ?? 0) >= 512;
            return (
              <div key={d.dev} className="disk">
                <div className="disk__head">
                  <div className="disk__title-row">
                    <div className="disk__name-wrap">
                      <span className="disk__model" title={d.model ?? d.dev}>
                        {d.model ?? d.dev}
                      </span>
                      <span className="pill disk__bus">{d.bus}</span>
                    </div>
                    <span className="disk__cap">
                      {d.temp != null ? `${d.temp.toFixed(0)} °C · ` : ""}
                      {fmtBytes(d.size)}
                    </span>
                  </div>
                  <div className={`disk__io-row${ioBusy ? " is-busy" : ""}`}>
                    <span className="disk__dev">{d.dev}</span>
                    <span className="disk__io">
                      R {fmtRate(d.read_bps)} · W {fmtRate(d.write_bps)}
                    </span>
                  </div>
                </div>

                <div className="disk__vols">
                  {d.volumes.map((v) => (
                    <VolumeRow key={v.mount} v={v} accent={accent} />
                  ))}
                </div>
              </div>
            );
          })}
        </div>
      )}
    </section>
  );
}
