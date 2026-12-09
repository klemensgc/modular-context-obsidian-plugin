export type BuildChannel = "stable" | "candidate" | "dev" | "other";
export declare const OFFICIAL_REPOS: Readonly<Record<string, BuildChannel>>;
export declare const CHANNELS: readonly BuildChannel[];
export declare function repoFromRemote(url: unknown): string | null;
export declare function channelForRemote(url: unknown): BuildChannel;
export declare function buildChannel(dir: string, readOrigin?: (dir: string) => string): BuildChannel;
export declare const RELEASE_CHANNELS: readonly ("stable" | "candidate")[];
export declare function releaseChannel(env?: Record<string, string | undefined>): "stable" | "candidate" | null;
