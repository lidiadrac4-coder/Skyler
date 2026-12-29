import type { VercelRequest } from "@vercel/node";

// Shared best-effort per-instance IP throttling for the backend functions.
// The leading underscore keeps Vercel from exposing this file as an endpoint.
// Serverless instances do not share the in-memory counter; configure a
// Vercel Firewall rate-limit rule for production enforcement.

export function clientAddress(req: VercelRequest): string {
  const forwardedHeader = req.headers["x-forwarded-for"];
  const forwarded = Array.isArray(forwardedHeader) ? forwardedHeader[0] : forwardedHeader;
  const realIPHeader = req.headers["x-real-ip"];
  const realIP = Array.isArray(realIPHeader) ? realIPHeader[0] : realIPHeader;
  const first = forwarded?.split(",")[0];
  return (first || realIP || "unknown").trim().slice(0, 128);
}

export function createRateLimiter(
  maxRequestsPerWindow: number,
  windowMs = 60_000,
): (address: string) => boolean {
  const requestWindows = new Map<string, { startedAt: number; count: number }>();
  return (address: string): boolean => {
    const now = Date.now();
    const current = requestWindows.get(address);
    if (!current || now - current.startedAt >= windowMs) {
      requestWindows.set(address, { startedAt: now, count: 1 });
      if (requestWindows.size > 2_000) {
        for (const [key, value] of requestWindows) {
          if (now - value.startedAt >= windowMs) requestWindows.delete(key);
        }
      }
      return true;
    }
    if (current.count >= maxRequestsPerWindow) return false;
    current.count += 1;
    return true;
  };
}
