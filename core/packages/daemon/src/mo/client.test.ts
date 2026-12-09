import test from "node:test";
import assert from "node:assert/strict";
import { Client, DEFAULT_PORT, ServiceDown, servicePort } from "./client";
import { StubService } from "./testing/stub-service";

test("port: MC_DOCK_PORT albo 47823; śmieci → domyślny", () => {
  assert.equal(servicePort({}), DEFAULT_PORT);
  assert.equal(servicePort({ MC_DOCK_PORT: "47991" }), 47991);
  assert.equal(servicePort({ MC_DOCK_PORT: "x" }), DEFAULT_PORT);
  assert.equal(servicePort({ MC_DOCK_PORT: "70000" }), DEFAULT_PORT);
});

test("nagłówek X-MC-Dock, JSON w obie strony; zamknięty port → ServiceDown", async () => {
  const stub = new StubService([{ name: "A_TOKEN", kind: "token", values: { value: "fake-client-value" } }]);
  const port = await stub.start();
  try {
    const r = await new Client(port).get("/api/secrets/whoami");
    assert.equal(r.status, 200);
    assert.equal(stub.calls[0].headers["x-mc-dock"], "1");
    const p = await new Client(port).post("/api/secrets/request", { refs: ["mo://NOPE"] });
    assert.equal(p.body.error, "not-available");
  } finally { await stub.stop(); }
  await assert.rejects(new Client(port).get("/api/secrets/list"), ServiceDown);
});
