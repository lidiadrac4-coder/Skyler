import type { VercelRequest, VercelResponse } from "@vercel/node";
import { Readable } from "node:stream";
import {
  decryptShareCapability,
  encryptShareCapability,
  headersForTarget,
  publicShareBaseURL,
  validatePublicMediaURL,
} from "./_capability";
import { clientAddress, createRateLimiter } from "../_rateLimit";

const PLAYLIST_LIMIT_BYTES = 2 * 1024 * 1024;
const MAX_REDIRECTS = 5;
// Shared media is untrusted upstream bytes served from the backend domain.
// Sandbox it (opaque origin, no scripts) while still letting a browser play
// a directly-opened video/audio/image share link.
const CONTENT_SECURITY_POLICY =
  "default-src 'none'; media-src 'self'; img-src 'self'; sandbox";
// Generous per-IP ceiling: one HLS playback is many requests (variant
// playlists, segments, keys, subtitles) and direct files use range
// requests, so this only stops runaway/abusive fetching, not playback.
const allowStreamRequest = createRateLimiter(600);

function firstQuery(value: string | string[] | undefined): string | undefined {
  return Array.isArray(value) ? value[0] : value;
}

function requestHeaders(req: VercelRequest): Record<string, string> {
  const result: Record<string, string> = {};
  for (const name of ["range", "if-range", "if-none-match", "if-modified-since", "accept"]) {
    const value = req.headers[name];
    if (typeof value === "string" && value.length < 2_048) {
      result[name] = value;
    }
  }
  return result;
}

// Rewritten share URLs carry no file extension, so players rely on the
// Content-Type we send. Never pass the upstream value through unchecked: a
// provider (or its error/challenge page) could otherwise serve text/html or
// image/svg+xml from the share domain. Allow known media types, recover the
// type from the upstream path extension when upstream sends a generic or
// disallowed type, and fall back to application/octet-stream.
const CONTENT_TYPE_BY_EXTENSION: Record<string, string> = {
  m3u8: "application/vnd.apple.mpegurl; charset=utf-8",
  mpd: "application/dash+xml",
  mp4: "video/mp4",
  m4v: "video/mp4",
  m4s: "video/iso.segment",
  ts: "video/mp2t",
  m2ts: "video/mp2t",
  mts: "video/mp2t",
  mkv: "video/x-matroska",
  mov: "video/quicktime",
  webm: "video/webm",
  avi: "video/x-msvideo",
  ogv: "video/ogg",
  mp3: "audio/mpeg",
  m4a: "audio/mp4",
  aac: "audio/aac",
  ogg: "audio/ogg",
  oga: "audio/ogg",
  flac: "audio/flac",
  wav: "audio/wav",
  vtt: "text/vtt; charset=utf-8",
  srt: "application/x-subrip; charset=utf-8",
  ass: "text/plain; charset=utf-8",
  ssa: "text/plain; charset=utf-8",
  ttml: "application/ttml+xml",
  dfxp: "application/ttml+xml",
  jpg: "image/jpeg",
  jpeg: "image/jpeg",
  png: "image/png",
  gif: "image/gif",
  webp: "image/webp",
  avif: "image/avif",
};

const ALLOWED_CONTENT_TYPES = new Set([
  "application/vnd.apple.mpegurl",
  "application/x-mpegurl",
  "application/mpegurl",
  "application/dash+xml",
  "application/ttml+xml",
  "application/x-subrip",
  "application/octet-stream",
  "text/vtt",
  "text/plain",
]);

// Types that say nothing about the actual media; the path extension is a
// better signal for these.
const GENERIC_CONTENT_TYPES = new Set([
  "",
  "application/octet-stream",
  "binary/octet-stream",
  "application/x-download",
  "application/unknown",
  "text/plain",
]);

function isAllowedContentType(mime: string): boolean {
  if (ALLOWED_CONTENT_TYPES.has(mime)) return true;
  if (mime.startsWith("video/") || mime.startsWith("audio/")) return true;
  // Raster images only: image/svg+xml can carry script.
  return mime.startsWith("image/") && mime !== "image/svg+xml";
}

function safeContentType(upstreamValue: string | null, finalURL: URL): string {
  const mime = (upstreamValue ?? "").split(";")[0].trim().toLowerCase();
  const validMime = /^[a-z0-9!#$&^_.+-]+\/[a-z0-9!#$&^_.+-]+$/.test(mime) ? mime : "";
  const extension = finalURL.pathname.toLowerCase().match(/\.([a-z0-9]+)$/)?.[1];
  const byExtension = extension ? CONTENT_TYPE_BY_EXTENSION[extension] : undefined;
  if (byExtension && (GENERIC_CONTENT_TYPES.has(validMime) || !isAllowedContentType(validMime))) {
    return byExtension;
  }
  if (isAllowedContentType(validMime)) {
    // Drop upstream parameters; re-add a charset only where text decoding
    // needs one.
    return validMime === "text/vtt" || validMime === "text/plain" ||
      validMime === "application/x-subrip" || validMime.endsWith("mpegurl")
      ? `${validMime}; charset=utf-8`
      : validMime;
  }
  return byExtension ?? "application/octet-stream";
}

function copyResponseHeaders(upstream: Response, res: VercelResponse, finalURL: URL): void {
  for (const name of [
    "content-length", "content-range", "accept-ranges", "etag", "last-modified",
  ]) {
    const value = upstream.headers.get(name);
    if (value) res.setHeader(name, value);
  }
  res.setHeader("Content-Type", safeContentType(upstream.headers.get("content-type"), finalURL));
  // Deliberately not forwarding upstream "content-disposition": a provider
  // must not force an attachment download with a spoofed filename from the
  // share domain. Shared media is served inline, with no filename.
  res.setHeader("Content-Disposition", "inline");
  res.setHeader("Content-Security-Policy", CONTENT_SECURITY_POLICY);
  res.setHeader("X-Content-Type-Options", "nosniff");
  res.setHeader("Cache-Control", "no-store");
}

async function readLimited(body: ReadableStream<Uint8Array>, limit: number): Promise<Uint8Array> {
  const reader = body.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      if (!value) continue;
      total += value.byteLength;
      if (total > limit) {
        await reader.cancel();
        throw new Error("HLS playlist exceeds the 2 MiB safety limit");
      }
      chunks.push(value);
    }
  } finally {
    reader.releaseLock();
  }
  const output = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    output.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return output;
}

async function proxyResponse(
  initialURL: URL,
  originalURL: string,
  providerHeaders: Record<string, string>,
  req: VercelRequest,
): Promise<Response> {
  let target = initialURL;
  let headers = headersForTarget(providerHeaders, originalURL, target.toString());
  const incoming = requestHeaders(req);
  Object.assign(headers, incoming);

  for (let attempt = 0; attempt <= MAX_REDIRECTS; attempt += 1) {
    await validatePublicMediaURL(target.toString());
    const response = await fetch(target, {
      method: req.method === "HEAD" ? "HEAD" : "GET",
      headers,
      redirect: "manual",
      signal: AbortSignal.timeout(55_000),
    });
    if (response.status >= 300 && response.status < 400) {
      const location = response.headers.get("location");
      if (!location || attempt === MAX_REDIRECTS) {
        throw new Error("Upstream redirect limit reached");
      }
      const redirected = await validatePublicMediaURL(new URL(location, target).toString());
      headers = headersForTarget(headers, target.toString(), redirected.toString());
      target = redirected;
      continue;
    }
    return response;
  }
  throw new Error("Too many upstream redirects");
}

async function rewritePlaylist(
  source: string,
  currentURL: URL,
  capability: ReturnType<typeof decryptShareCapability>,
  baseURL: string,
): Promise<string> {
  const makePublicURL = async (raw: string): Promise<string> => {
    const reference = raw.trim();
    if (!reference || reference.startsWith("data:") || reference.startsWith("skd:")) return raw;
    const target = await validatePublicMediaURL(new URL(reference, currentURL).toString());
    const childHeaders = headersForTarget(
      capability.headers,
      capability.url,
      target.toString(),
    );
    const token = encryptShareCapability({
      url: target.toString(),
      headers: childHeaders,
      expiresAt: capability.expiresAt,
    });
    const publicURL = new URL("/api/share/stream", baseURL);
    publicURL.searchParams.set("cap", token);
    return publicURL.toString();
  };

  const lines = source.split(/\r?\n/);
  const output: string[] = [];
  for (const line of lines) {
    if (!line.trim()) {
      output.push(line);
      continue;
    }
    if (line.trimStart().startsWith("#")) {
      let rewritten = line;
      const matches = [...line.matchAll(/URI="([^"]+)"/g)];
      for (const match of matches) {
        const original = match[1];
        const replacement = await makePublicURL(original);
        rewritten = rewritten.replace(`URI="${original}"`, `URI="${replacement}"`);
      }
      output.push(rewritten);
    } else {
      output.push(await makePublicURL(line));
    }
  }
  return output.join("\n");
}

export default async function handler(req: VercelRequest, res: VercelResponse) {
  res.setHeader("Cache-Control", "no-store");
  res.setHeader("Content-Security-Policy", CONTENT_SECURITY_POLICY);
  res.setHeader("X-Content-Type-Options", "nosniff");
  res.setHeader("Content-Disposition", "inline");
  if (req.method !== "GET" && req.method !== "HEAD") {
    res.setHeader("Allow", "GET, HEAD");
    return res.status(405).end();
  }
  if (!process.env.BLOB_READ_WRITE_TOKEN?.trim()) {
    return res.status(503).json({ error: "share_service_not_configured" });
  }
  if (!allowStreamRequest(clientAddress(req))) {
    res.setHeader("Retry-After", "60");
    return res.status(429).json({ error: "rate_limited" });
  }

  try {
    const token = firstQuery(req.query.cap);
    if (!token || token.length > 32_768) return res.status(400).json({ error: "invalid_share_link" });
    const capability = decryptShareCapability(token);
    const target = await validatePublicMediaURL(capability.url);
    const upstream = await proxyResponse(target, capability.url, capability.headers, req);
    const finalURL = upstream.url ? new URL(upstream.url) : target;
    copyResponseHeaders(upstream, res, finalURL);
    res.status(upstream.status);

    const contentType = (upstream.headers.get("content-type") ?? "").toLowerCase();
    const isPlaylist = finalURL.pathname.toLowerCase().endsWith(".m3u8") ||
      contentType.includes("mpegurl") || contentType.includes("x-mpegurl");

    if (req.method === "HEAD" || !upstream.body || !upstream.ok) {
      if (req.method === "HEAD" || !upstream.body) return res.end();
      const stream = Readable.fromWeb(upstream.body as never);
      stream.on("error", () => res.destroy());
      return stream.pipe(res);
    }

    if (isPlaylist) {
      const bytes = await readLimited(upstream.body, PLAYLIST_LIMIT_BYTES);
      const playlist = new TextDecoder("utf-8").decode(bytes);
      const baseURL = publicShareBaseURL(req);
      const rewritten = await rewritePlaylist(playlist, finalURL, capability, baseURL);
      res.setHeader("Content-Type", "application/vnd.apple.mpegurl; charset=utf-8");
      res.setHeader("Content-Length", Buffer.byteLength(rewritten, "utf8"));
      return res.status(upstream.status).send(rewritten);
    }

    const stream = Readable.fromWeb(upstream.body as never);
    stream.on("error", () => res.destroy());
    return stream.pipe(res);
  } catch (error) {
    if (res.headersSent) return res.destroy();
    // Do not pass internal/upstream error messages (which can contain the
    // provider URL or host-validation details) to whoever holds the link.
    console.error("share stream failed", error);
    return res.status(400).json({ error: "could_not_retrieve_shared_media" });
  }
}
