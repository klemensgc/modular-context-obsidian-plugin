// Google Workspace account card in the onboarding view. "Connected" only when the Claude Code tools in this
// vault accept the account; otherwise the card says the account is signed in but the tools are not ready.

import type { AccountIndex } from "@mc/shared";

export type ToolsReady = { ok: true } | { ok: false; reason: string };

export function renderConnectedAccountCard(
  host: HTMLElement,
  opts: {
    account: AccountIndex;
    ready: ToolsReady;
    iconSvg: string;
    relativeTime: (iso: string) => string;
    onManage: () => void;
  },
): void {
  const { account, ready } = opts;
  const card = host.createDiv({ cls: "mc-account-card is-connected" });

  const avatar = card.createDiv({ cls: "mc-account-avatar" });
  avatar.innerHTML = opts.iconSvg;

  const body = card.createDiv({ cls: "mc-account-body" });
  const titleRow = body.createDiv({ cls: "mc-account-title-row" });
  titleRow.createEl("strong", { text: "Google Workspace" });

  body.createDiv({ cls: "mc-account-email", text: account.email });

  const status = body.createDiv({ cls: "mc-account-status" });
  status.createSpan({ cls: "mc-account-status-dot" });
  const statusText = status.createSpan({ cls: "mc-account-status-text" });
  if (ready.ok) {
    const when = account.lastRefreshed ?? account.connectedAt;
    const whenLabel = account.lastRefreshed ? "Last sync" : "Connected";
    statusText.setText(`Connected · ${whenLabel} ${opts.relativeTime(when)}`);
  } else {
    status.addClass("is-not-ready");
    statusText.setText(`Signed in · tools not ready: ${ready.reason}`);
    status.setAttr("title", ready.reason);
  }

  const actions = card.createDiv({ cls: "mc-account-actions" });
  const manageBtn = actions.createEl("button", {
    cls: "mc-account-manage-btn",
    text: "Manage",
  });
  manageBtn.addEventListener("click", () => opts.onManage());
}
