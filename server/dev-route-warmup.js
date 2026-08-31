const http = require("node:http");
const https = require("node:https");

/**
 * Forces Next.js dev mode to compile a route immediately at server startup
 * instead of on the first real request.
 *
 * `next dev` compiles each route lazily, on demand. For a route with a heavy
 * bundle (this app's `/office` pulls in react-three-fiber/Three.js) that
 * first compile can take several seconds — long enough that the very first
 * request after every server start (or after Next's on-demand-entries cache
 * evicts an inactive route) exceeds an ordinary HTTP client timeout and looks
 * like the server is unreachable, even though it answers instantly once
 * compiled. Pre-warming absorbs that cost during startup instead of on
 * whichever request happens to arrive first.
 *
 * A plain in-process loopback request — no external tooling, no WSL-specific
 * behavior — because the bottleneck is server-side compilation, not the
 * network path to the client.
 */

const DEFAULT_ROUTES = ["/api/health", "/office"];
const WARMUP_TIMEOUT_MS = 120_000;

const warmRoute = ({ port, useHttps, path, log, logError }) => {
  const client = useHttps ? https : http;
  const start = Date.now();

  const req = client.get(
    {
      hostname: "127.0.0.1",
      port,
      path,
      timeout: WARMUP_TIMEOUT_MS,
      rejectUnauthorized: false,
    },
    (res) => {
      res.resume();
      res.on("end", () => {
        log(`[dev-route-warmup] compiled ${path} in ${Date.now() - start}ms (status ${res.statusCode})`);
      });
    }
  );
  req.on("timeout", () => req.destroy(new Error(`warmup of ${path} timed out`)));
  req.on("error", (err) => {
    logError(`[dev-route-warmup] failed to warm ${path}`, err);
  });
};

/**
 * Fire-and-forget warmup requests for `routes` against the just-started
 * server. Intended for dev mode only — a production build has no on-demand
 * compilation step, so there is nothing to warm.
 */
const startDevRouteWarmup = ({
  port,
  useHttps = false,
  routes = DEFAULT_ROUTES,
  log = () => {},
  logError = () => {},
} = {}) => {
  for (const path of routes) {
    warmRoute({ port, useHttps, path, log, logError });
  }
};

module.exports = { startDevRouteWarmup, DEFAULT_ROUTES };
