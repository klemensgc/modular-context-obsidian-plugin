/** Uprząż testów furtki: prawdziwa RemoteGate + autorytet na wolnym porcie od systemu, sterowany zegar, logowanie hasłem i odwołanie urządzenia. */
import { request } from "node:http";
import { RemoteAuthority } from "../authority";
import { RemoteGate } from "../gate";
import { envelope, enrollProof, freePort, makeDeviceKeys, makeState, TEST_PASSWORD, type DeviceKeys } from "./fixtures";
import type { RemoteState } from "../state-schema";

export interface Res { status: number; json: any }
export function http(port: number, method: string, path: string, headers: Record<string, string> = {}, body?: string): Promise<Res> {
  return new Promise((resolve, reject) => {
    const r = request({ host: "127.0.0.1", port, method, path, agent: false, headers: { Host: `localhost:${port}`, ...headers } }, (res) => {
      const parts: Buffer[] = [];
      res.on("data", (c) => parts.push(c));
      res.on("end", () => { let json: any = null; try { json = JSON.parse(Buffer.concat(parts).toString("utf8")); } catch { /* */ } resolve({ status: res.statusCode ?? 0, json }); });
    });
    r.on("error", reject);
    if (body !== undefined) r.write(body);
    r.end();
  });
}

export async function makeRig(t: { after(fn: () => unknown): void }, clock: { now: number }) {
  const port = await freePort();
  const origin = `http://localhost:${port}`;
  const authority = new RemoteAuthority({ now: () => clock.now });
  const gate = new RemoteGate({ authority, port, now: () => clock.now, failDelayMs: 0 });
  t.after(() => gate.close());
  const mac = await makeDeviceKeys();
  authority.hello(Buffer.alloc(32, 9));
  authority.setState(makeState({ origin, macEcdh: mac.ecdhPub }));
  await gate.settled();
  const post = (path: string, body: unknown) => http(port, "POST", path, { Origin: origin, "Content-Type": "application/json" }, JSON.stringify(body));
  /** Logowanie hasłem; `deviceId` = znane urządzenie (to samo id i klucz), bez niego = nowe urządzenie. */
  const login = async (keys: DeviceKeys, deviceId?: string) => {
    const hello = await http(port, "GET", "/r/api/hello");
    return post("/r/api/login/password", { nonce: hello.json.nonce, password: TEST_PASSWORD, proof: await enrollProof(keys, hello.json.nonce),
      device: { ...(deviceId ? { id: deviceId } : {}), name: "Test Phone", kind: "iphone", signPub: keys.signPub, ecdhPub: keys.ecdhPub } });
  };
  const revoke = async (id: string) => {
    const st = structuredClone(authority.state!) as RemoteState;
    st.devices.find((d) => d.id === id)!.revokedAt = clock.now;
    st.ack = Math.max(st.ack, ...authority.pendingOps.map((o) => o.n));
    authority.setState(st);
    await gate.settled();
  };
  return { port, origin, authority, gate, post, login, revoke, envelope };
}
export { makeDeviceKeys, envelope };
