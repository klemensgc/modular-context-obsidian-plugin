interface Contents { id: number; getURL(): string }
interface PermissionDetails { requestingUrl?: string; isMainFrame?: boolean; securityOrigin?: string; mediaTypes?: string[]; mediaType?: string }

/** Electron's request handler uses mediaTypes[], while its check handler uses
 * mediaType. Both must allow only this window's audio from the board main frame.
 * https://www.electronjs.org/docs/latest/api/session */
export function allowsDockMicrophone(kind: "request" | "check", boardUrl: string, own: Contents | null, contents: Contents | null,
  permission: string, details: PermissionDetails | undefined, requestingOrigin?: string): boolean {
  if (!own || !contents || own.id !== contents.id || permission !== "media" || details?.isMainFrame !== true
    || own.getURL() !== boardUrl || details.requestingUrl !== boardUrl) return false;
  const origin = new URL(boardUrl).origin;
  if ((details.securityOrigin !== undefined && details.securityOrigin !== origin)
    || (kind === "check" && requestingOrigin !== origin)) return false;
  return kind === "request" ? Array.isArray(details.mediaTypes) && details.mediaTypes.length === 1 && details.mediaTypes[0] === "audio"
    : details.mediaType === "audio";
}
