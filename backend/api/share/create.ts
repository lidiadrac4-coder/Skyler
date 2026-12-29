import type { VercelRequest, VercelResponse } from "@vercel/node";
import {
  encryptShareCapability,
  publicShareBaseURL,
  sanitizeProviderHeaders,
  validatePublicMediaURL,
} from "./_capability";
import { clientAddress, createRateLimiter } from "../_rateLimit";

const allowRequest = createRateLimiter(20);

export default async function handler(req: VercelRequest, res: VercelResponse) {
  res.setHeader("Cache-Control", "no-store, private");
  res.setHeader("Content-Security-Policy", "default-src 'none'; sandbox");
  res.setHeader("X-Content-Type-Options", "nosniff");
  if (req.method !== "POST") {
    res.setHeader("Allow", "POST");
    return res.status(405).json({ error: "method_not_allowed" });
  }
  if (!process.env.BLOB_READ_WRITE_TOKEN?.trim()) {
    return res.status(503).json({ error: "share_service_not_configured" });
  }
  if (!allowRequest(clientAddress(req))) {
    res.setHeader("Retry-After", "60");
    return res.status(429).json({ error: "rate_limited" });
  }

  try {
    const body = typeof req.body === "string" ? JSON.parse(req.body) : req.body;
    if (!body || typeof body.url !== "string" || body.url.length > 8_192) {
      return res.status(400).json({ error: "invalid_media_url" });
    }
    const mediaURL = await validatePublicMediaURL(body.url);
    const headers = sanitizeProviderHeaders(body.headers);
    const requestedExpiry = Number(body.expiresInSeconds ?? 86_400);
    const expiresInSeconds = Number.isFinite(requestedExpiry)
      ? Math.min(86_400, Math.max(60, Math.floor(requestedExpiry)))
      : 86_400;
    const expiresAt = Date.now() + expiresInSeconds * 1_000;
    const capability = encryptShareCapability({
      url: mediaURL.toString(),
      headers,
      expiresAt,
    });
    const baseURL = publicShareBaseURL(req);
    const shareURL = new URL("/api/share/stream", baseURL);
    shareURL.searchParams.set("cap", capability);
    return res.status(200).json({
      url: shareURL.toString(),
      expiresAt: new Date(expiresAt).toISOString(),
    });
  } catch (error) {
    console.error("share create failed", error);
    return res.status(400).json({ error: "could_not_create_share_link" });
  }
}
