import test from "node:test";
import assert from "node:assert/strict";
import { allowsDockMicrophone } from "./dock-permissions";

test("Electron audio permission requires own board main frame and denies video, mixed, unknown and foreign requests", () => {
  const url = "http://127.0.0.1:47823/", origin = url.slice(0, -1);
  const own = { id: 7, getURL: () => url };
  const details = { requestingUrl: url, isMainFrame: true, securityOrigin: origin, mediaTypes: ["audio"], mediaType: "audio" };
  for (const kind of ["request", "check"] as const) {
    const allow = (wc: any = own, patch = {}, permission = "media", requestingOrigin = origin) => allowsDockMicrophone(kind, url, own, wc, permission, { ...details, ...patch }, requestingOrigin);
    assert.equal(allow(), true);
    assert.equal(allow(null), false);
    assert.equal(allow({ ...own, id: 8 }), false);
    assert.equal(allow(own, {}, "geolocation"), false);
    assert.equal(allow(own, { isMainFrame: false }), false);
    assert.equal(allow(own, { requestingUrl: "http://127.0.0.1:47823/other" }), false);
    assert.equal(allow(own, { securityOrigin: "https://example.test" }), false);
    assert.equal(allow(own, { mediaTypes: ["audio", "video"], mediaType: "video" }), false);
    assert.equal(allow(own, { mediaTypes: [], mediaType: "unknown" }), false);
    assert.equal(allow(own, { mediaTypes: undefined, mediaType: undefined }), false);
    if (kind === "check") assert.equal(allow(own, {}, "media", "http://localhost:47823"), false);
  }
});
