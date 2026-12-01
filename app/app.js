// ---------------------------------------------------------------------------
// app.js - Express web app that serves a status page and Prometheus metrics
// ---------------------------------------------------------------------------
const express = require("express");      // web framework (handles routes/requests)
const client = require("prom-client");   // Prometheus client library (creates metrics)

const app = express();                    // create the Express application
const PORT = process.env.PORT || 3000;    // read port from env (default 3000) instead of hard-coding

// Collect default system metrics: CPU, memory, event-loop lag, GC, open handles...
client.collectDefaultMetrics();

// Custom metric 1: a COUNTER (only goes up) of requests.
// Labels let Prometheus split the numbers by method / route / status code,
// which is what makes error-rate queries and alerts possible.
const httpRequests = new client.Counter({
  name: "http_requests_total",
  help: "Total number of HTTP requests",
  labelNames: ["method", "route", "status_code"],
});

// Custom metric 2: a HISTOGRAM of request duration (used for latency / p95 graphs).
const httpDuration = new client.Histogram({
  name: "http_request_duration_seconds",
  help: "HTTP request duration in seconds",
  labelNames: ["method", "route", "status_code"],
  buckets: [0.005, 0.01, 0.05, 0.1, 0.25, 0.5, 1, 2.5], // latency buckets in seconds
});

// Middleware: runs for every request and records the two metrics above.
app.use((req, res, next) => {
  // Skip /metrics and /health, otherwise Prometheus scrapes and Kubernetes probes
  // would drown out real user traffic.
  if (req.path === "/metrics" || req.path === "/health") return next();

  const stopTimer = httpDuration.startTimer(); // start the stopwatch
  res.on("finish", () => {                     // fires when the response has been sent
    const labels = {
      method: req.method,
      // Use the route pattern, not the raw URL, to avoid unlimited label values
      // (random URLs would otherwise create millions of time series).
      route: req.route ? req.route.path : "unmatched",
      status_code: res.statusCode,
    };
    httpRequests.inc(labels);  // +1 request
    stopTimer(labels);         // record how long it took
  });
  next(); // pass control to the real route handler
});

// Home route (UI): returns a small HTML status page.
app.get("/", (req, res) => {
  res.send(`
    <!DOCTYPE html>
    <html>
    <head>
      <title>DevOps Monitoring App</title>
      <style>
        body {
          font-family: Arial, sans-serif;
          background: #0f172a;
          color: #e5e7eb;
          display: flex;
          align-items: center;
          justify-content: center;
          height: 100vh;
          margin: 0;
        }
        .card {
          background: #020617;
          padding: 30px;
          border-radius: 10px;
          box-shadow: 0 10px 30px rgba(0,0,0,0.6);
          max-width: 500px;
          text-align: center;
        }
        h1 { color: #38bdf8; }
        .badge {
          display: inline-block;
          margin-top: 10px;
          padding: 6px 12px;
          border-radius: 999px;
          background: #22c55e;
          color: #022c22;
          font-weight: bold;
          font-size: 14px;
        }
        .links { margin-top: 20px; }
        a { color: #38bdf8; text-decoration: none; margin: 0 10px; }
        a:hover { text-decoration: underline; }
      </style>
    </head>
    <body>
      <div class="card">
        <h1>🚀 DevOps Monitoring App</h1>
        <p>This Node.js app exposes Prometheus metrics.</p>
        <span class="badge">STATUS: RUNNING</span>
        <div class="links">
          <a href="/health">Health</a>
          <a href="/metrics">Metrics</a>
        </div>
      </div>
    </body>
    </html>
  `);
});

// Health check: Kubernetes readiness/liveness probes call this.
app.get("/health", (req, res) => res.send("ok"));

// Prometheus scrape endpoint: returns all metrics in Prometheus text format.
app.get("/metrics", async (req, res) => {
  res.set("Content-Type", client.register.contentType); // tell Prometheus the format
  res.end(await client.register.metrics());             // metrics() is async in prom-client v15
});

// Start the server and handle shutdown signals.
function start() {
  const server = app.listen(PORT, () => console.log(`Listening on port ${PORT}`));

  // Kubernetes sends SIGTERM before killing a pod (rolling update, scale-down).
  // Stop accepting new connections, finish in-flight ones, then exit cleanly.
  const shutdown = (signal) => {
    console.log(`${signal} received, shutting down gracefully`);
    server.close(() => process.exit(0));
    setTimeout(() => process.exit(1), 10000).unref(); // force-exit after 10s if stuck
  };
  process.on("SIGTERM", () => shutdown("SIGTERM"));
  process.on("SIGINT", () => shutdown("SIGINT"));
  return server;
}

// Only start listening when run directly (`node app.js`).
// When a test does require("./app"), it gets the app without a port being opened.
if (require.main === module) start();

module.exports = app;
