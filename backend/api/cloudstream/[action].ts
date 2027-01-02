import type { VercelRequest, VercelResponse } from "@vercel/node";
import { clientAddress, createRateLimiter } from "../_rateLimit";

const allowRequest = createRateLimiter(30);
const MAX_BODY_BYTES = 128 * 1024;
const ALLOWED_ACTIONS = new Set(["search", "load", "resolve", "subtitles"]);

function json(res: VercelResponse, status: number, body: Record<string, unknown>) {
  res.setHeader("Cache-Control", "no-store, private");
  res.setHeader("Content-Type", "application/json; charset=utf-8");
  res.setHeader("X-Content-Type-Options", "nosniff");
  return res.status(status).json(body);
}

function parseBody(req: VercelRequest): Record<string, unknown> | null {
  try {
    const raw = typeof req.body === "string" ? JSON.parse(req.body) : req.body;
    if (!raw || typeof raw !== "object" || Array.isArray(raw)) return null;
    return raw as Record<string, unknown>;
  } catch {
    return null;
  }
}

export default async function handler(req: VercelRequest, res: VercelResponse) {
  res.setHeader("Cache-Control", "no-store, private");
  res.setHeader("X-Content-Type-Options", "nosniff");
  const address = clientAddress(req);
  if (!allowRequest(address)) {
    res.setHeader("Retry-After", "60");
    return json(res, 429, { error: "rate_limited" });
  }

  const bridgeBase = process.env.CLOUDSTREAM_BRIDGE_URL?.trim();
  const bridgeToken = process.env.CLOUDSTREAM_BRIDGE_TOKEN?.trim();
  if (!bridgeBase || !bridgeToken) {
    return json(res, 503, { error: "cloudstream_bridge_not_configured" });
  }
  let base: URL;
  try {
    base = new URL(bridgeBase);
    if (base.protocol !== "https:" || base.username || base.password) throw new Error("invalid");
  } catch {
    return json(res, 503, { error: "cloudstream_bridge_url_invalid" });
  }

  const actionValue = req.query.action;
  const action = Array.isArray(actionValue) ? actionValue[0] : actionValue;

  if (req.method === "GET" && action === "health") {
    try {
      const upstream = await fetch(new URL("/v1/health", base), {
        headers: { Authorization: `Bearer ${bridgeToken}`, Accept: "application/json" },
        signal: AbortSignal.timeout(8_000),
      });
      if (!upstream.ok) return json(res, 502, { error: "cloudstream_bridge_unhealthy" });
      const value = await upstream.json() as Record<string, unknown>;
      return json(res, 200, { cloudstream: value.cloudstream === true, status: value.status ?? "ok" });
    } catch {
      return json(res, 502, { error: "cloudstream_bridge_unavailable" });
    }
  }

  if (req.method !== "POST") {
    res.setHeader("Allow", "GET, POST");
    return json(res, 405, { error: "method_not_allowed" });
  }
  if (!action || !ALLOWED_ACTIONS.has(action)) return json(res, 404, { error: "action_not_found" });

  const declaredLength = Number(req.headers["content-length"] || 0);
  if (Number.isFinite(declaredLength) && declaredLength > MAX_BODY_BYTES) {
    return json(res, 413, { error: "request_too_large" });
  }
  const body = parseBody(req);
  if (!body || Buffer.byteLength(JSON.stringify(body), "utf8") > MAX_BODY_BYTES) {
    return json(res, 400, { error: "invalid_request_body" });
  }

  try {
    const upstream = await fetch(new URL(`/v1/cloudstream/${action}`, base), {
      method: "POST",
      headers: {
        Authorization: `Bearer ${bridgeToken}`,
        "Content-Type": "application/json",
        Accept: "application/json",
      },
      body: JSON.stringify(body),
      signal: AbortSignal.timeout(25_000),
    });
    const text = await upstream.text();
    if (text.length > 2 * 1024 * 1024) return json(res, 502, { error: "bridge_response_too_large" });
    let payload: unknown;
    try { payload = JSON.parse(text); }
    catch { return json(res, 502, { error: "invalid_bridge_response" }); }
    if (!upstream.ok) return json(res, upstream.status, { error: "cloudstream_bridge_request_failed" });
    return res.status(200).json(payload as Record<string, unknown>);
  } catch (error) {
    const timedOut = error instanceof Error && error.name === "TimeoutError";
    return json(res, timedOut ? 504 : 502, {
      error: timedOut ? "cloudstream_bridge_timeout" : "cloudstream_bridge_unavailable",
    });
  }
}
