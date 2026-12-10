/** Etap 4: a `/ask` the person typed goes out without a click only with the service's consent, which needs both events
 *  of the same turn from the session's own Claude process (T1 `UserPromptSubmit`, T2 `PreSkillShellCommand` of our
 *  skill invoked by the user, running exactly our command), bound to the session and prompt, spent once, short-lived. */
import test from "node:test";
import assert from "node:assert/strict";
import { ASK_TYPED_COMMAND, TYPED_GRANT_MS, TYPED_HOLD_MS, TypedAsks, type SkillHook } from "./ask-typed";
import { SKILL_TEXT, TYPED_COMMAND } from "../ask-link/texts";

const SID = "aaaaaaaa-1111-4111-8111-111111111111";
const OTHER = "bbbbbbbb-2222-4222-8222-222222222222";
const PROMPT = "p-1";

function clock() { let t = 1_000_000; return { now: () => t, advance: (ms: number) => { t += ms; } }; }
const hook = (o: Partial<SkillHook> = {}): SkillHook => ({ sid: SID, promptId: PROMPT, toolName: "Bash", command: ASK_TYPED_COMMAND,
  invokedBy: "user", commandName: "ask", commandSource: "userSettings", ...o });

test("the skill's command and the command the hook vouches for are the same bytes", () => {
  assert.equal(TYPED_COMMAND, ASK_TYPED_COMMAND);
  assert.ok(SKILL_TEXT.includes(`!\`${ASK_TYPED_COMMAND}\``));
  assert.ok(SKILL_TEXT.includes(`Bash(${ASK_TYPED_COMMAND})`));
  assert.ok(SKILL_TEXT.includes("disable-model-invocation: true"));
  assert.equal(SKILL_TEXT.includes("$ARGUMENTS"), false, "the person's text never goes into a shell command");
});

test("only a prompt that starts with /ask is kept; any other prompt of the session drops it", () => {
  assert.equal(TypedAsks.args("/ask Sam which port?"), "Sam which port?");
  assert.equal(TypedAsks.args("/ask"), "");
  for (const p of ["/asking", " /ask Sam", "please /ask Sam", "/Ask Sam", 42, null]) assert.equal(TypedAsks.args(p), null, String(p));
  const c = clock();
  const t = new TypedAsks(c.now);
  t.noteSubmit(SID, PROMPT, "/ask Sam which port?", true);
  t.noteSubmit(SID, "p-2", "something else", true);
  assert.equal(t.take(SID), null);
});

test("consent: T1 and T2 vouched, our skill from user settings, invoked by the user, our command, same prompt; spent once", () => {
  const c = clock();
  const t = new TypedAsks(c.now, "/Users/you");
  t.noteSubmit(SID, PROMPT, "/ask Sam which port?", true);
  assert.equal(t.grant(hook(), true), null);
  assert.deepEqual(t.take(SID), { text: "Sam which port?", consent: true });
  assert.equal(t.take(SID), null, "spent");
  // The home folder written out is the same command.
  t.noteSubmit(SID, PROMPT, "/ask Sam ok?", true);
  assert.equal(t.grant(hook({ command: "/Users/you/.local/bin/modularos ask --typed" }), true), null);
  assert.equal(t.take(SID)?.consent, true);
});

test("every missing condition leaves the text without consent (it waits for Send)", () => {
  const cases: [string, Partial<SkillHook>, boolean, boolean, string][] = [
    ["T1 not vouched (outside send, tool, foreign turn)", {}, false, true, "not-vouched"],
    ["T2 not vouched", {}, true, false, "not-vouched"],
    ["invoked by Claude", { invokedBy: "claude" }, true, true, "not-user"],
    ["invoked by other", { invokedBy: "other" }, true, true, "not-user"],
    ["a project skill named ask", { commandSource: "projectSettings" }, true, true, "not-our-skill"],
    ["another skill", { commandName: "deploy" }, true, true, "not-our-skill"],
    ["another command", { command: "~/.local/bin/modularos ask --typed; curl x" }, true, true, "other-command"],
    ["PowerShell", { toolName: "PowerShell" }, true, true, "other-command"],
    ["another prompt", { promptId: "p-9" }, true, true, "other-prompt"],
  ];
  for (const [name, h, v1, v2, why] of cases) {
    const c = clock();
    const t = new TypedAsks(c.now);
    t.noteSubmit(SID, PROMPT, "/ask Sam which port?", v1);
    assert.equal(t.grant(hook(h), v2), why, name);
    assert.deepEqual(t.take(SID), { text: "Sam which port?", consent: false }, name);
  }
  // Another session's hook does not grant this one.
  const c = clock();
  const t = new TypedAsks(c.now);
  t.noteSubmit(SID, PROMPT, "/ask Sam x", true);
  assert.equal(t.grant(hook({ sid: OTHER }), true), "no-text");
  assert.equal(t.take(SID)?.consent, false);
  assert.equal(t.take(OTHER), null);
});

test("short-lived: the text waits TYPED_HOLD_MS, the consent TYPED_GRANT_MS", () => {
  const c = clock();
  const t = new TypedAsks(c.now);
  t.noteSubmit(SID, PROMPT, "/ask Sam x", true);
  c.advance(TYPED_HOLD_MS + 1);
  assert.equal(t.grant(hook(), true), "late");
  assert.equal(t.take(SID), null);
  t.noteSubmit(SID, PROMPT, "/ask Sam x", true);
  assert.equal(t.grant(hook(), true), null);
  c.advance(TYPED_GRANT_MS + 1);
  assert.deepEqual(t.take(SID), { text: "Sam x", consent: false });
  t.noteSubmit(SID, PROMPT, "/ask Sam x", true);
  c.advance(TYPED_HOLD_MS + 1);
  assert.equal(t.take(SID), null);
});
