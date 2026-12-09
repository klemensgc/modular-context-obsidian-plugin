/** Real `exec` and `httpGet` for the app installer (Node built-ins, no Obsidian). */
import * as fs from "fs";
import type { Exec, ExecResult, HttpGet, HttpResponse } from "./app-install";

export const nodeExec: Exec = (file, args, timeoutMs = 60_000) =>
  new Promise<ExecResult>((resolve) => {
    let cp: typeof import("child_process");
    try { cp = require("child_process"); } catch { resolve({ code: -1, stdout: "", stderr: "no child_process" }); return; }
    try {
      cp.execFile(file, args, { timeout: timeoutMs, maxBuffer: 8 * 1024 * 1024, encoding: "utf8" }, (err, stdout, stderr) => {
        const code = err ? (typeof (err as any).code === "number" ? (err as any).code : -1) : 0;
        resolve({ code, stdout: String(stdout ?? ""), stderr: String(stderr ?? "") });
      });
    } catch (e) {
      resolve({ code: -1, stdout: "", stderr: e instanceof Error ? e.message : String(e) });
    }
  });

const IDLE_TIMEOUT_MS = 60_000;

/** One HTTPS GET, no redirects followed (the caller checks every hop). */
export const nodeHttpGet: HttpGet = (url, signal) =>
  new Promise<HttpResponse>((resolve, reject) => {
    const https: typeof import("https") = require("https");
    const req = https.get(url, {
      headers: { "User-Agent": "modularOS-obsidian-plugin", Accept: "application/octet-stream" },
      timeout: IDLE_TIMEOUT_MS,
      signal,
    }, (res) => {
      const status = res.statusCode ?? 0;
      const location = typeof res.headers.location === "string" ? res.headers.location : undefined;
      resolve({
        status,
        location,
        discard: () => { res.resume(); },
        text: (maxBytes) => new Promise<string>((ok, bad) => {
          const chunks: Buffer[] = [];
          let n = 0;
          res.on("data", (c: Buffer) => {
            n += c.length;
            if (n > maxBytes) { res.destroy(new Error("response too large")); return; }
            chunks.push(c);
          });
          res.on("end", () => ok(Buffer.concat(chunks).toString("utf8")));
          res.on("error", bad);
          res.on("aborted", () => bad(new Error("aborted")));
        }),
        saveTo: (dest, maxBytes) => new Promise<number>((ok, bad) => {
          const out = fs.createWriteStream(dest, { mode: 0o600 });
          let n = 0;
          let done = false;
          const failWith = (e: Error) => {
            if (done) return;
            done = true;
            res.destroy();
            out.destroy();
            bad(e);
          };
          res.on("data", (c: Buffer) => {
            n += c.length;
            if (n > maxBytes) failWith(new Error("file too large"));
          });
          res.on("error", failWith);
          res.on("aborted", () => failWith(new Error("aborted")));
          out.on("error", failWith);
          out.on("finish", () => {
            if (done) return;
            if (!res.complete) { failWith(new Error("connection closed early")); return; }
            done = true;
            ok(n);
          });
          res.pipe(out);
        }),
      });
    });
    req.on("timeout", () => req.destroy(new Error("timed out")));
    req.on("error", reject);
  });
