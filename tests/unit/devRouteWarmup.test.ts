// @vitest-environment node

import { describe, expect, it } from "vitest";
import http from "node:http";

const closeServer = (server: http.Server) =>
  new Promise<void>((resolve) => server.close(() => resolve()));

const waitFor = async (check: () => boolean, timeoutMs = 2000) => {
  const start = Date.now();
  while (!check()) {
    if (Date.now() - start > timeoutMs) throw new Error("condition never became true");
    await new Promise((r) => setTimeout(r, 10));
  }
};

describe("startDevRouteWarmup", () => {
  it("requests every configured route against the local port", async () => {
    const seenPaths: string[] = [];
    const server = http.createServer((req, res) => {
      seenPaths.push(req.url ?? "");
      res.statusCode = 200;
      res.end("ok");
    });
    await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
    const address = server.address();
    if (!address || typeof address === "string") throw new Error("expected a port");

    const { startDevRouteWarmup } = await import("../../server/dev-route-warmup");
    const logs: string[] = [];
    startDevRouteWarmup({
      port: address.port,
      routes: ["/api/health", "/office"],
      log: (msg: string) => logs.push(msg),
      logError: (msg: string) => logs.push(msg),
    });

    await waitFor(() => seenPaths.includes("/api/health") && seenPaths.includes("/office"));
    expect(seenPaths.sort()).toEqual(["/api/health", "/office"]);
    await waitFor(() => logs.length >= 2);
    expect(logs.some((l) => l.includes("/office"))).toBe(true);

    await closeServer(server);
  });

  it("logs an error instead of throwing when the route is unreachable", async () => {
    const { startDevRouteWarmup } = await import("../../server/dev-route-warmup");
    const errors: string[] = [];
    // Nothing listens on this port.
    startDevRouteWarmup({
      port: 1,
      routes: ["/office"],
      log: () => {},
      logError: (msg: string) => errors.push(msg),
    });

    await waitFor(() => errors.length >= 1, 5000);
    expect(errors[0]).toContain("/office");
  });
});
