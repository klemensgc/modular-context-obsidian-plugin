import test from "node:test";
import assert from "node:assert/strict";
import { OwnerIdleSampler } from "./owner-idle";

test("ownerIdle: pierwszy odczyt null, potem wartość z cache; najwyżej jedno próbkowanie na 5 s", async () => {
  let now = 1_000_000;
  let reads = 0;
  let value = 1234;
  const s = new OwnerIdleSampler(async () => { reads++; return value; }, 5000, () => now);
  assert.equal(s.get(), null);
  assert.equal(reads, 0, "próbkowanie startuje asynchronicznie");
  await s.settle();
  assert.equal(reads, 1);
  assert.equal(s.get(), 1234);
  now += 4_999;
  value = 99;
  assert.equal(s.get(), 1234);
  await s.settle();
  assert.equal(reads, 1, "w oknie 5 s bez nowego ioreg");
  now += 1;
  assert.equal(s.get(), 1234, "przeterminowana wartość wraca od razu");
  await s.settle();
  assert.equal(reads, 2);
  assert.equal(s.get(), 99);
});

test("ownerIdle: równoległe odczyty nie mnożą próbkowań; błąd → null", async () => {
  let now = 0;
  let reads = 0;
  let fail = false;
  let release!: () => void;
  const s = new OwnerIdleSampler(() => { reads++; return fail ? Promise.reject(new Error("ioreg")) : new Promise<number>((r) => { release = () => r(7); }); }, 5000, () => now);
  s.get(); s.get(); s.get();
  await Promise.resolve();
  assert.equal(reads, 1);
  release();
  await s.settle();
  assert.equal(s.get(), 7);
  fail = true;
  now += 5_000;
  s.get();
  await s.settle();
  assert.equal(s.get(), null);
});
