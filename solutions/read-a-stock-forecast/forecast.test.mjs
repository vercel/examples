import assert from "node:assert/strict";
import test from "node:test";
import forecast from "./api/forecast.ts";

test("a lost response can only repeat reads of the original forecast", async t => {
  const id = "run_" + "a".repeat(32);
  const workspaceId = "ws_" + "b".repeat(32);
  const projectId = "prj_" + "c".repeat(32);
  const versionId = "ver_" + "d".repeat(32);
  const token = "e".repeat(64);
  const receipt = { runId: id, workspaceId, projectId, versionId };
  const expected = { trials: 10000, stockouts: 623, totalShortfall: 9774 };
  const me = { workspaceId, projectId, environment: "development", backend: "aws", expiresAt: null, scopes: ["read"] };
  const run = {
    id, versionId, job: "measure", lineage: null, error: null, artifacts: [],
    attempts: [{ id: "attempt", exitCode: 0, launched: true, status: "succeeded" }], output: expected, status: "succeeded",
    contentExpiresAt: new Date(Date.now() + 60000).toISOString(),
  };
  const proof = {
    runId: id, backend: "aws", status: "succeeded", artifacts: [],
    attempts: run.attempts, attemptCount: 1,
  };
  const env = process.env;
  t.after(() => { process.env = env; });
  process.env = {
    FORECAST_OWNER_TOKEN: token, FORECAST_READ_KEY: "private-key",
    FORECAST_RECEIPT: JSON.stringify(receipt),
  };

  const path = "/v1/runs/" + id;
  const requests = [];
  t.mock.method(globalThis, "fetch", async (url, init) => {
    const { origin, pathname } = new URL(url);
    requests.push([origin, init.method, pathname, init.redirect, init.headers.authorization]);
    if (pathname === "/v1/me") return Response.json(me);
    if (pathname === path) return Response.json(run);
    return Response.json(proof);
  });
  async function read(key = token, method = "GET", suffix = "") {
    const headers = key ? { authorization: "Bearer " + key } : {};
    const response = await forecast.fetch(new Request("https://example.org/api/forecast" + suffix,
      { method, headers }));
    assert.equal(response.headers.get("cache-control"), "private, no-store");
    return [response.status, await response.json()];
  }

  assert.deepEqual(await read(""), [200, { source: "local control", result: expected }]);
  assert.equal((await read("f".repeat(64)))[0], 404);
  assert.equal((await read(token, "POST"))[0], 405);
  assert.equal((await read(token, "GET", "?run=other"))[0], 400);
  assert.equal(requests.length, 0);

  run.status = "running";
  assert.deepEqual(await read(), [202, { status: "pending" }]);
  run.status = "succeeded";
  await read(); // the caller lost the reply
  assert.deepEqual(await read(), [200, { source: "verified run", result: expected }]);
  const check = ["/v1/me", path, path + "/evidence"];
  assert.deepEqual(requests.map(r => r[2]), [...check.slice(0, 2), ...check, ...check]);

  const refused = [502, { status: "unconfirmed" }];
  for (const [record, key, bad] of [
    [me, "projectId", "other"], [me, "workspaceId", "other"],
    [me, "environment", "production"], [me, "scopes", ["read", "run"]],
    [me, "expiresAt", "2020-01-01T00:00:00Z"],
    [run, "id", "other"], [run, "versionId", "other"],
    [run, "job", "other"], [run, "lineage", "replay"],
    [run, "output", { private: true }], [proof, "runId", "other"],
    [run, "contentExpiresAt", "2020-01-01T00:00:00Z"],
  ]) {
    const saved = record[key];
    record[key] = bad;
    assert.deepEqual(await read(), refused);
    record[key] = saved;
  }
  for (const [origin, method, target, redirect, auth] of requests) {
    assert.ok(check.includes(target));
    assert.deepEqual([origin, method, redirect, auth],
      ["https://primitivesystems.dev", "GET", "error", "Bearer private-key"]);
  }
});
