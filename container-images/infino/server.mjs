import { createServer } from "node:http";
import { timingSafeEqual } from "node:crypto";
import { connect, IndexSpec, BUILDER_ID } from "@infino-ai/infino";

const PORT = Number.parseInt(process.env.PORT ?? "80", 10);
const HOST = process.env.HOST ?? "0.0.0.0";
const URI = (process.env.INFINO_URI || "memory://").trim();
const API_KEYS = (process.env.INFINO_API_KEY || "")
  .split(",")
  .map((k) => k.trim())
  .filter(Boolean);

if (API_KEYS.length === 0) {
  console.error("INFINO_API_KEY is required (comma-separated API keys). Refusing to start unauthenticated.");
  process.exit(1);
}

const isRemote = /^(s3|az|gs):\/\//.test(URI);

const ENV_TO_STORE_OPT = [
  ["AWS_ACCESS_KEY_ID", "aws_access_key_id"],
  ["AWS_SECRET_ACCESS_KEY", "aws_secret_access_key"],
  ["AWS_SESSION_TOKEN", "aws_session_token"],
  ["AWS_REGION", "aws_region"],
  ["AWS_ENDPOINT_URL", "aws_endpoint"],
  ["AWS_ALLOW_HTTP", "aws_allow_http"],
  ["AWS_VIRTUAL_HOSTED_STYLE_REQUEST", "aws_virtual_hosted_style_request"],
  ["AZURE_STORAGE_ACCOUNT_NAME", "azure_storage_account_name"],
  ["AZURE_STORAGE_ACCOUNT_KEY", "azure_storage_account_key"],
  ["AZURE_STORAGE_SAS_KEY", "azure_storage_sas_key"],
  ["GOOGLE_SERVICE_ACCOUNT_KEY", "google_service_account_key"],
];

const storageOptions = {};
for (const [envKey, optKey] of ENV_TO_STORE_OPT) {
  if (process.env[envKey]) storageOptions[optKey] = process.env[envKey];
}

const connectOpts = {};
if (Object.keys(storageOptions).length > 0) connectOpts.storageOptions = storageOptions;
if (isRemote) {
  const cacheDir = process.env.INFINO_CACHE_DIR ?? "/tmp/infino-cache";
  if (cacheDir && cacheDir !== "none") {
    connectOpts.cacheDir = cacheDir;
    connectOpts.cacheBudgetBytes = Number.parseInt(
      process.env.INFINO_CACHE_BUDGET_BYTES ?? String(256 * 1024 * 1024),
      10,
    );
  }
  connectOpts.validate = true;
}
if (process.env.INFINO_MEMORY_BUDGET_BYTES) {
  connectOpts.connectionMemoryBudgetBytes = Number.parseInt(process.env.INFINO_MEMORY_BUDGET_BYTES, 10);
}

const db = connect(URI, connectOpts);
const storageScheme = URI.includes("://") ? URI.slice(0, URI.indexOf("://") + 3) : "local";

const TABLE_NAME_RE = /^[a-zA-Z0-9_-]{1,64}$/;
const MAX_BODY_BYTES = 10 * 1024 * 1024;

function serializeJson(value) {
  return JSON.stringify(value, (_k, v) => (typeof v === "bigint" ? Number(v) : v));
}

function sendJson(res, status, payload) {
  const body = Buffer.from(serializeJson(payload));
  res.writeHead(status, {
    "content-type": "application/json; charset=utf-8",
    "content-length": String(body.length),
  });
  res.end(body);
}

function readJson(req) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let size = 0;
    req.on("data", (chunk) => {
      size += chunk.length;
      if (size > MAX_BODY_BYTES) {
        reject(Object.assign(new Error("request body too large"), { status: 413 }));
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });
    req.on("end", () => {
      if (chunks.length === 0) return resolve({});
      try {
        resolve(JSON.parse(Buffer.concat(chunks).toString("utf8")));
      } catch {
        reject(Object.assign(new Error("invalid JSON body"), { status: 400 }));
      }
    });
    req.on("error", reject);
  });
}

function isAuthorized(req) {
  const auth = req.headers.authorization || "";
  const token = auth.startsWith("Bearer ") ? auth.slice(7).trim() : String(req.headers["x-api-key"] || "").trim();
  if (!token) return false;
  const given = Buffer.from(token);
  for (const key of API_KEYS) {
    const expected = Buffer.from(key);
    if (given.length === expected.length && timingSafeEqual(given, expected)) return true;
  }
  return false;
}

function statusForError(err) {
  if (typeof err?.status === "number") return err.status;
  const msg = String(err?.message || "");
  if (/already\s*exists|conflict/i.test(msg)) return 409;
  if (/not\s*found|no such table/i.test(msg)) return 404;
  if (/invalid|required|expected/i.test(msg)) return 400;
  return 500;
}

const server = createServer(async (req, res) => {
  try {
    const url = new URL(req.url || "/", `http://${req.headers.host || "localhost"}`);
    const { pathname } = url;

    if (req.method === "GET" && pathname === "/health") {
      return sendJson(res, 200, {
        status: "ok",
        engine: "infino",
        version: BUILDER_ID,
        storage: storageScheme,
      });
    }

    if (!isAuthorized(req)) {
      return sendJson(res, 401, { error: "unauthorized" });
    }

    if (req.method === "GET" && pathname === "/v1/tables") {
      return sendJson(res, 200, { tables: db.listTables() });
    }

    if (req.method === "POST" && pathname === "/v1/tables") {
      const body = await readJson(req);
      if (!body.name || !TABLE_NAME_RE.test(body.name)) {
        return sendJson(res, 400, { error: "invalid or missing table name" });
      }
      if (!body.schema || typeof body.schema !== "object") {
        return sendJson(res, 400, { error: "schema object is required" });
      }
      let spec = new IndexSpec();
      for (const col of body.fts || []) spec = spec.fts(col);
      for (const vec of body.vectors || []) spec = spec.vector(vec.column, vec.dim, vec.metric || "cosine");
      db.createTable(body.name, body.schema, spec);
      return sendJson(res, 201, { name: body.name, created: true });
    }

    const docsMatch = pathname.match(/^\/v1\/tables\/([a-zA-Z0-9_-]{1,64})\/documents$/);
    if (req.method === "POST" && docsMatch) {
      const name = docsMatch[1];
      const body = await readJson(req);
      if (!Array.isArray(body.documents) || body.documents.length === 0) {
        return sendJson(res, 400, { error: "documents array is required" });
      }
      const table = db.openTable(name);
      table.append(body.documents);
      return sendJson(res, 200, { name, appended: body.documents.length });
    }

    const searchMatch = pathname.match(/^\/v1\/tables\/([a-zA-Z0-9_-]{1,64})\/search$/);
    if (req.method === "POST" && searchMatch) {
      const name = searchMatch[1];
      const body = await readJson(req);
      const k = Number.isInteger(body.k) && body.k > 0 ? body.k : 10;
      const mode = body.mode || "bm25";
      const table = db.openTable(name);
      let results;
      if (mode === "bm25") {
        if (!body.column || typeof body.query !== "string") {
          return sendJson(res, 400, { error: "bm25 search requires column and query" });
        }
        results = table.bm25Search(body.column, body.query, k, { projection: body.projection });
      } else if (mode === "vector") {
        if (!body.column || !Array.isArray(body.vector)) {
          return sendJson(res, 400, { error: "vector search requires column and vector" });
        }
        results = table.vectorSearch(body.column, body.vector, k, {
          projection: body.projection,
          filter: body.filter,
        });
      } else if (mode === "hybrid") {
        if (!body.textColumn || typeof body.query !== "string" || !body.vectorColumn || !Array.isArray(body.vector)) {
          return sendJson(res, 400, { error: "hybrid search requires textColumn, query, vectorColumn, and vector" });
        }
        results = table.hybridSearch(body.textColumn, body.query, body.vectorColumn, body.vector, k, {
          projection: body.projection,
        });
      } else {
        return sendJson(res, 400, { error: `unsupported search mode: ${mode}` });
      }
      return sendJson(res, 200, { mode, results });
    }

    if (req.method === "POST" && pathname === "/v1/sql") {
      const body = await readJson(req);
      if (typeof body.sql !== "string" || !body.sql.trim()) {
        return sendJson(res, 400, { error: "sql string is required" });
      }
      const rows = db.querySql(body.sql);
      return sendJson(res, 200, { rows });
    }

    return sendJson(res, 404, { error: "not found" });
  } catch (err) {
    return sendJson(res, statusForError(err), { error: String(err?.message || err) });
  }
});

server.listen(PORT, HOST, () => {
  console.log(JSON.stringify({ msg: "listening", host: HOST, port: PORT, storage: storageScheme }));
});

function shutdown(signal) {
  console.log(JSON.stringify({ msg: "shutting down", signal }));
  server.close(() => process.exit(0));
  server.closeIdleConnections?.();
}

process.on("SIGTERM", () => shutdown("SIGTERM"));
process.on("SIGINT", () => shutdown("SIGINT"));
