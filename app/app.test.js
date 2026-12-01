// Tests use Node's built-in test runner (`node --test`): no extra dependencies,
// so package-lock.json stays valid for `npm ci`.
const { test, before, after } = require("node:test");
const assert = require("node:assert");
const app = require("./app");

let server;
let base;

before(async () => {
  // Port 0 = let the OS pick a free port, so tests never clash with anything.
  await new Promise((resolve) => { server = app.listen(0, "127.0.0.1", resolve); });
  base = `http://127.0.0.1:${server.address().port}`;
});

after(() => {
  server.closeAllConnections(); // drop keep-alive sockets so the process can exit
  server.close();
});

test("GET /health returns ok", async () => {
  const res = await fetch(`${base}/health`);
  assert.strictEqual(res.status, 200);
  assert.strictEqual(await res.text(), "ok");
});

test("GET / returns the HTML status page", async () => {
  const res = await fetch(`${base}/`);
  assert.strictEqual(res.status, 200);
  assert.match(await res.text(), /DevOps Monitoring App/);
});

test("GET /metrics exposes http_requests_total for the / route", async () => {
  await fetch(`${base}/`); // generate at least one counted request
  const text = await (await fetch(`${base}/metrics`)).text();
  assert.match(text, /http_requests_total\{[^}]*route="\/"/);
});
