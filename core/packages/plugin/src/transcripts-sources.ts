/** Default source list of the TRANSCRIPTS panel when data.json has no `transcriptSources`.
 *
 *  Empty = every backlog transcript whose header has a `**Source:**` line. Settings → "Transcripts:
 *  sources" takes comma-separated words; then only transcripts whose Source contains one of them
 *  (case-insensitive) are listed. */
export const DEFAULT_TRANSCRIPT_SOURCES: readonly string[] = [];
