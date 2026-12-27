import { useCallback, useEffect, useState } from "react";
import { getRemoteDesk, setRemoteDesk, type RemoteDesk } from "../api";
import { Segmented } from "./Segmented";

// The public Remote Desk tunnel (Cloudflare) as a switch.
//
// The switch is the *wish*; the pill underneath is the *fact*, and they are
// allowed to disagree for a while. Turning it on while nobody is logged in is
// the ordinary case: the tunnel is a user service, so it comes up at the next
// login and the pill says "waiting" until it does. Turning it off with a
// tunnel that was started by hand still stops it, which is why the server
// pokes its watcher on every request.
//
// Nothing here is polled while the tab is hidden, and the whole card is absent
// on a system that does not have Remote Desk.

export interface RemoteDeskCardProps {
  accent: string;
  onError: (e: unknown) => void;
}

type Tone = "ok" | "warn" | "off";

function describe(r: RemoteDesk): { tone: Tone; label: string; hint: string } {
  const host = r.hostname || "the public hostname";
  if (r.wanted && r.tunnel && r.gateway) {
    return { tone: "ok", label: "Online", hint: `Reachable at https://${host} — password login.` };
  }
  if (r.wanted && r.tunnel) {
    return { tone: "warn", label: "Gateway down", hint: "Tunnel is up but the login gateway is not answering; it runs inside your desktop session." };
  }
  if (r.wanted) {
    return { tone: "warn", label: "Waiting", hint: "Starts when the desktop session is up (it is a user service), then connects to Cloudflare." };
  }
  if (r.tunnel) {
    return { tone: "warn", label: "Running outside the switch", hint: "Started by hand. Switching Off stops it." };
  }
  return { tone: "off", label: "Off", hint: `https://${host} is not reachable.` };
}

export function RemoteDeskCard({ accent, onError }: RemoteDeskCardProps) {
  const [rd, setRd] = useState<RemoteDesk | null>(null);
  const [busy, setBusy] = useState(false);

  useEffect(() => {
    let alive = true;
    const poll = () => {
      if (document.hidden) return;
      getRemoteDesk()
        .then((r) => alive && setRd(r))
        .catch(onError);
    };
    poll();
    const id = setInterval(poll, 3000);
    document.addEventListener("visibilitychange", poll);
    return () => {
      alive = false;
      clearInterval(id);
      document.removeEventListener("visibilitychange", poll);
    };
  }, [onError]);

  const onChange = useCallback(
    (on: boolean) => {
      setBusy(true);
      setRemoteDesk(on)
        .then((r) => setRd(r.remote_desk))
        .catch(onError)
        .finally(() => setBusy(false));
    },
    [onError],
  );

  if (!rd?.available) return null;
  const d = describe(rd);

  return (
    <section className="card rd-card">
      <div className="rd-head">
        <h2>Remote Desk</h2>
        <div className="rd-pills">
          <span className={`pill${d.tone === "ok" ? " is-ok" : d.tone === "warn" ? " is-warn" : ""}`}>{d.label}</span>
          {rd.locked ? <span className="pill">locked by NixOS</span> : null}
        </div>
      </div>
      <div className={busy || rd.locked ? "rd-switch is-disabled" : "rd-switch"}>
        <Segmented<"off" | "on">
          label="Remote Desk public access"
          accent={accent}
          value={rd.wanted ? "on" : "off"}
          onChange={(v) => {
            if (!busy && !rd.locked) onChange(v === "on");
          }}
          options={[
            { value: "off", label: "Off", sub: "closes the tunnel" },
            { value: "on", label: "On", sub: "kept open after reboot" },
          ]}
        />
      </div>
      <p className="hint">{d.hint}</p>
    </section>
  );
}
