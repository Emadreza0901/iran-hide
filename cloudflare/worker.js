var __defProp = Object.defineProperty;
var __name = (target, value) => __defProp(target, "name", { value, configurable: true });

// src/worker.js
var SESSION_COOKIE = "__Host-ih_session";
var SESSION_DAYS = 7;
var MAX_CONFIGS = 100;
var encoder = new TextEncoder();
function json(data, status = 200, headers = {}) {
  return Response.json(data, {
    status,
    headers: { "Cache-Control": "no-store", ...headers }
  });
}
__name(json, "json");
function randomToken() {
  const bytes = crypto.getRandomValues(new Uint8Array(32));
  return Array.from(bytes, (b) => b.toString(16).padStart(2, "0")).join("");
}
__name(randomToken, "randomToken");
async function sha256(value) {
  const digest = await crypto.subtle.digest("SHA-256", encoder.encode(value));
  return Array.from(
    new Uint8Array(digest),
    (b) => b.toString(16).padStart(2, "0")
  ).join("");
}
__name(sha256, "sha256");
async function passwordHash(password, saltHex) {
  const salt = saltHex ? Uint8Array.from(saltHex.match(/.{2}/g), (x) => parseInt(x, 16)) : crypto.getRandomValues(new Uint8Array(16));
  const key = await crypto.subtle.importKey(
    "raw",
    encoder.encode(password),
    "PBKDF2",
    false,
    ["deriveBits"]
  );
  const bits = await crypto.subtle.deriveBits({
    name: "PBKDF2",
    hash: "SHA-256",
    salt,
    iterations: 1e5
  }, key, 256);
  const hash = Array.from(
    new Uint8Array(bits),
    (b) => b.toString(16).padStart(2, "0")
  ).join("");
  const saltString = Array.from(
    salt,
    (b) => b.toString(16).padStart(2, "0")
  ).join("");
  return `${saltString}:${hash}`;
}
__name(passwordHash, "passwordHash");
async function verifyPassword(password, stored) {
  const [salt, expected] = stored.split(":");
  const actual = (await passwordHash(password, salt)).split(":")[1];
  if (actual.length !== expected.length) return false;
  let diff = 0;
  for (let i = 0; i < actual.length; i++) {
    diff |= actual.charCodeAt(i) ^ expected.charCodeAt(i);
  }
  return diff === 0;
}
__name(verifyPassword, "verifyPassword");
function cookie(token, maxAge) {
  return `${SESSION_COOKIE}=${token}; Path=/; HttpOnly; Secure; SameSite=Strict; Max-Age=${maxAge}`;
}
__name(cookie, "cookie");
function getCookie(request, name) {
  const value = request.headers.get("Cookie") || "";
  const item = value.split(";").map((x) => x.trim()).find((x) => x.startsWith(name + "="));
  return item ? item.slice(name.length + 1) : null;
}
__name(getCookie, "getCookie");
function getSessionToken(request) {
  const authorization = request.headers.get("Authorization") || "";
  const bearer = authorization.match(/^Bearer\s+([a-f0-9]{64})$/i);
  if (bearer) return bearer[1].toLowerCase();
  return getCookie(request, SESSION_COOKIE);
}
__name(getSessionToken, "getSessionToken");
async function currentUser(request, env) {
  const token = getSessionToken(request);
  if (!token) return null;
  const sessionId = await sha256(token);
  const now = Math.floor(Date.now() / 1e3);
  return await env.DB.prepare(`
    SELECT users.id, users.email
    FROM sessions
    JOIN users ON users.id = sessions.user_id
    WHERE sessions.id = ? AND sessions.expires_at > ?
  `).bind(sessionId, now).first();
}
__name(currentUser, "currentUser");
async function createSession(userId, env) {
  const token = randomToken();
  const id = await sha256(token);
  const now = Math.floor(Date.now() / 1e3);
  const expires = now + SESSION_DAYS * 86400;
  await env.DB.prepare(`
    INSERT INTO sessions (id, user_id, expires_at, created_at)
    VALUES (?, ?, ?, ?)
  `).bind(id, userId, expires, now).run();
  return token;
}
__name(createSession, "createSession");
var worker_default = {
  async fetch(request, env) {
    try {
      const url = new URL(request.url);
      const path = url.pathname;
      const method = request.method;
      if (!env.DB) return json({ error: "Database binding missing" }, 500);
      if (["POST", "DELETE", "PUT", "PATCH"].includes(method)) {
        const origin = request.headers.get("Origin");
        if (origin && origin !== url.origin) {
          return json({ error: "Invalid origin" }, 403);
        }
      }
      if (path === "/api/health" && method === "GET") {
        return json({
          name: "IRAN HIDE API",
          status: "online",
          version: "0.1.0"
        });
      }
      if (method === "GET" && env.ASSETS) {
        const asset = await env.ASSETS.fetch(request);
        if (asset.status !== 404) return asset;
      }
      if ((path === "/api/register" || path === "/api/app/register") && method === "POST") {
        const isAppRequest = path === "/api/app/register";
        const body = await request.json();
        const email = String(body.email || "").trim().toLowerCase();
        const password = String(body.password || "");
        if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) {
          return json({ error: "Invalid email" }, 400);
        }
        if (password.length < 12 || password.length > 128) {
          return json({ error: "Password must be 12-128 characters" }, 400);
        }
        const userId = crypto.randomUUID();
        const subscriptionId = crypto.randomUUID();
        const now = Math.floor(Date.now() / 1e3);
        const token = randomToken();
        const hash = await passwordHash(password);
        try {
          await env.DB.batch([
            env.DB.prepare(`
              INSERT INTO users (id, email, password_hash, created_at)
              VALUES (?, ?, ?, ?)
            `).bind(userId, email, hash, now),
            env.DB.prepare(`
              INSERT INTO subscriptions (id, user_id, token_hash, created_at)
              VALUES (?, ?, ?, ?)
            `).bind(subscriptionId, userId, await sha256(token), now)
          ]);
        } catch {
          return json({ error: "Account could not be created. Email may already exist." }, 409);
        }
        const session = await createSession(userId, env);
        const response = {
          status: "success",
          user: { id: userId, email },
          subscription_url: `${url.origin}/sub/${token}`
        };
        if (isAppRequest) response.access_token = session;
        return json(response, 201, {
          "Set-Cookie": cookie(session, SESSION_DAYS * 86400)
        });
      }
      if ((path === "/api/login" || path === "/api/app/login") && method === "POST") {
        const isAppRequest = path === "/api/app/login";
        const body = await request.json();
        const email = String(body.email || "").trim().toLowerCase();
        const password = String(body.password || "");
        const user = await env.DB.prepare(
          "SELECT id, email, password_hash FROM users WHERE email = ?"
        ).bind(email).first();
        if (!user || !await verifyPassword(password, user.password_hash)) {
          return json({ error: "Invalid email or password" }, 401);
        }
        const session = await createSession(user.id, env);
        const response = {
          status: "success",
          user: { id: user.id, email: user.email }
        };
        if (isAppRequest) response.access_token = session;
        return json(response, 200, {
          "Set-Cookie": cookie(session, SESSION_DAYS * 86400)
        });
      }
      if (path === "/api/logout" && method === "POST") {
        const token = getSessionToken(request);
        if (token) {
          await env.DB.prepare("DELETE FROM sessions WHERE id = ?").bind(await sha256(token)).run();
        }
        return json({ status: "success" }, 200, {
          "Set-Cookie": cookie("", 0)
        });
      }
      if (path === "/api/me" && method === "GET") {
        const user = await currentUser(request, env);
        if (!user) return json({ error: "Unauthorized" }, 401);
        const count = await env.DB.prepare(
          "SELECT COUNT(*) AS total FROM configurations WHERE user_id = ?"
        ).bind(user.id).first();
        return json({
          status: "success",
          user,
          configurations_count: count.total,
          max_configurations: MAX_CONFIGS
        });
      }
      if (path === "/api/configs" && method === "GET") {
        const user = await currentUser(request, env);
        if (!user) return json({ error: "Unauthorized" }, 401);
        const result = await env.DB.prepare(`
          SELECT id, name, config_data, created_at
          FROM configurations WHERE user_id = ?
          ORDER BY created_at DESC
        `).bind(user.id).all();
        return json({ configurations: result.results });
      }
      if (path === "/api/configs" && method === "POST") {
        const user = await currentUser(request, env);
        if (!user) return json({ error: "Unauthorized" }, 401);
        const body = await request.json();
        const name = String(body.name || "").trim();
        const config = String(body.config_data || "");
        if (!name || name.length > 80 || !config || config.length > 65536) {
          return json({ error: "Invalid name or configuration" }, 400);
        }
        const count = await env.DB.prepare(
          "SELECT COUNT(*) AS total FROM configurations WHERE user_id = ?"
        ).bind(user.id).first();
        if (count.total >= MAX_CONFIGS) {
          return json({ error: "Configuration limit reached" }, 409);
        }
        const id = crypto.randomUUID();
        const now = Math.floor(Date.now() / 1e3);
        await env.DB.prepare(`
          INSERT INTO configurations (id, user_id, name, config_data, created_at)
          VALUES (?, ?, ?, ?, ?)
        `).bind(id, user.id, name, config, now).run();
        return json({ status: "success", id }, 201);
      }
      if (path.startsWith("/api/configs/") && method === "DELETE") {
        const user = await currentUser(request, env);
        if (!user) return json({ error: "Unauthorized" }, 401);
        const id = path.slice("/api/configs/".length);
        const result = await env.DB.prepare(`
          DELETE FROM configurations WHERE id = ? AND user_id = ?
        `).bind(id, user.id).run();
        if (!result.meta.changes) return json({ error: "Not found" }, 404);
        return json({ status: "success" });
      }
      if (path === "/api/subscription/rotate" && method === "POST") {
        const user = await currentUser(request, env);
        if (!user) return json({ error: "Unauthorized" }, 401);
        const token = randomToken();
        await env.DB.prepare(`
          UPDATE subscriptions SET token_hash = ? WHERE user_id = ?
        `).bind(await sha256(token), user.id).run();
        return json({
          status: "success",
          subscription_url: `${url.origin}/sub/${token}`
        });
      }
      if (path.startsWith("/sub/") && method === "GET") {
        const token = path.slice("/sub/".length);
        if (!/^[a-f0-9]{64}$/.test(token)) {
          return new Response("Not found", { status: 404 });
        }
        const subscription = await env.DB.prepare(
          "SELECT user_id FROM subscriptions WHERE token_hash = ?"
        ).bind(await sha256(token)).first();
        if (!subscription) return new Response("Not found", { status: 404 });
        const result = await env.DB.prepare(`
          SELECT config_data FROM configurations
          WHERE user_id = ? ORDER BY created_at ASC
        `).bind(subscription.user_id).all();
        return new Response(
          result.results.map((row) => row.config_data).join("\n"),
          {
            headers: {
              "Content-Type": "text/plain; charset=utf-8",
              "Cache-Control": "no-store"
            }
          }
        );
      }
      return json({ error: "Not found" }, 404);
    } catch (error) {
      console.error("IRAN HIDE API error:", error);
      return json({ error: "Internal server error" }, 500);
    }
  }
};
export {
  worker_default as default
};
//# sourceMappingURL=worker.js.map