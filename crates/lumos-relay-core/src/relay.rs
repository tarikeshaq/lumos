//! The framework-agnostic relay: routing, auth and the watch-facing endpoints.

use std::cell::RefCell;
use std::collections::HashMap;
use std::rc::Rc;

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use subtle::ConstantTimeEq;

use crate::config::Config;
use crate::error::Error;
use crate::traits::{Clock, Http, Kv, Method, Request, Response, Rng};

pub(crate) const KEY_ROOMS: &str = "cache:rooms";
const CACHE_TTL_S: u64 = 600;
const NAME_MAX_CHARS: usize = 24;
const SCENES_MAX: usize = 20;
const ROOMS_MAX: usize = 30;
const RATE_LIMIT_MS: u64 = 300;
const DEFAULT_TRANSITION_MS: i64 = 400;
/// Cron refresh window.
const CRON_WINDOW_S: u64 = 48 * 3600;

/// Best-effort per-room rate limiter. Clone it to share across `Relay`
/// values built per request on a host that keeps instance memory.
#[derive(Clone, Default)]
pub struct RateLimiter {
    last: Rc<RefCell<HashMap<String, u64>>>,
}

impl RateLimiter {
    /// True if a command for `room` may go out now (and records it).
    fn allow(&self, room: &str, now_ms: u64) -> bool {
        let mut m = self.last.borrow_mut();
        if let Some(&t) = m.get(room)
            && now_ms.saturating_sub(t) < RATE_LIMIT_MS
        {
            return false;
        }
        m.insert(room.to_string(), now_ms);
        true
    }
}

pub struct Relay<H, K, C, R> {
    pub(crate) cfg: Config,
    pub(crate) http: H,
    pub(crate) kv: K,
    pub(crate) clock: C,
    pub(crate) rng: R,
    limiter: RateLimiter,
}

/// A room as cached in KV.
#[derive(Serialize, Deserialize)]
struct RoomInfo {
    id: String,
    n: String,
    /// `grouped_light` id.
    g: String,
    ct: bool,
}

#[derive(Serialize, Deserialize)]
struct SceneInfo {
    id: String,
    n: String,
}

#[derive(Deserialize)]
struct StateBody {
    on: Option<bool>,
    b: Option<i64>,
    ct: Option<i64>,
    tms: Option<i64>,
}

fn truncate(s: &str) -> String {
    s.chars().take(NAME_MAX_CHARS).collect()
}

fn json_response(status: u16, v: &Value) -> Response {
    Response {
        status,
        headers: vec![("content-type".into(), "application/json".into())],
        body: serde_json::to_vec(v).unwrap_or_else(|_| b"{\"ok\":false}".to_vec()),
    }
}

pub(crate) fn html_response(status: u16, body: &str) -> Response {
    Response {
        status,
        headers: vec![("content-type".into(), "text/html; charset=utf-8".into())],
        body: body.as_bytes().to_vec(),
    }
}

fn ok() -> Response {
    json_response(200, &json!({"ok": true}))
}

fn error_response(e: &Error) -> Response {
    json_response(e.status(), &json!({"ok": false, "err": e.code()}))
}

pub(crate) fn key_matches(given: &str, expected: &str) -> bool {
    !expected.is_empty() && bool::from(given.as_bytes().ct_eq(expected.as_bytes()))
}

pub(crate) fn query_param(query: &str, name: &str) -> Option<String> {
    form_urlencoded::parse(query.as_bytes())
        .find(|(k, _)| k == name)
        .map(|(_, v)| v.into_owned())
}

/// Hue brightness (float percent) to the watch's 1..=100 integer.
fn brightness(gl: &Value) -> u8 {
    gl.pointer("/dimming/brightness")
        .and_then(Value::as_f64)
        .map_or(100, |b| b.round().clamp(1.0, 100.0) as u8)
}

fn on(gl: &Value) -> bool {
    gl.pointer("/on/on")
        .and_then(Value::as_bool)
        .unwrap_or(false)
}

fn str_at<'a>(v: &'a Value, ptr: &str) -> Option<&'a str> {
    v.pointer(ptr).and_then(Value::as_str)
}

impl<H: Http, K: Kv, C: Clock, R: Rng> Relay<H, K, C, R> {
    pub fn new(cfg: Config, http: H, kv: K, clock: C, rng: R) -> Self {
        Self {
            cfg,
            http,
            kv,
            clock,
            rng,
            limiter: RateLimiter::default(),
        }
    }

    /// Share a rate limiter that outlives this `Relay`.
    pub fn with_limiter(mut self, limiter: RateLimiter) -> Self {
        self.limiter = limiter;
        self
    }

    pub async fn handle(&self, req: Request) -> Response {
        match self.route(req).await {
            Ok(r) => r,
            Err(e) => error_response(&e),
        }
    }

    /// Daily cron: refresh tokens expiring within 48 hours.
    pub async fn scheduled(&self) -> Result<(), Error> {
        self.refresh_if_expiring(CRON_WINDOW_S).await
    }

    async fn route(&self, req: Request) -> Result<Response, Error> {
        let (path, query) = req.target.split_once('?').unwrap_or((&req.target, ""));
        let segs: Vec<&str> = path.trim_matches('/').split('/').collect();
        match (req.method, segs.as_slice()) {
            (Method::Get, ["setup"]) => self.setup(query).await,
            (Method::Get, ["oauth", "callback"]) => self.oauth_callback(query).await,
            (_, ["v1", rest @ ..]) => {
                self.authenticate(&req)?;
                self.route_v1(req.method, rest, &req.body).await
            }
            _ => Err(Error::NotFound),
        }
    }

    fn authenticate(&self, req: &Request) -> Result<(), Error> {
        let given = req
            .header("authorization")
            .and_then(|h| h.strip_prefix("Bearer "))
            .unwrap_or("");
        if key_matches(given, &self.cfg.device_key) {
            Ok(())
        } else {
            Err(Error::BadKey)
        }
    }

    async fn route_v1(
        &self,
        method: Method,
        segs: &[&str],
        body: &[u8],
    ) -> Result<Response, Error> {
        match (method, segs) {
            (Method::Get, ["health"]) => self.health().await,
            (Method::Get, ["rooms"]) => self.list_rooms().await,
            (Method::Get, ["rooms", id]) => self.get_room(id).await,
            (Method::Post, ["rooms", id, "state"]) => self.set_state(id, body).await,
            (Method::Get, ["rooms", id, "scenes"]) => self.list_scenes(id).await,
            (Method::Post, ["scenes", id, "recall"]) => self.recall_scene(id).await,
            _ => Err(Error::NotFound),
        }
    }

    async fn health(&self) -> Result<Response, Error> {
        let tokens = self.load_tokens().await?;
        let now = self.now_s();
        let refresh_dead = tokens
            .as_ref()
            .is_some_and(|t| t.refresh_exp.is_some_and(|e| e <= now));
        let linked = tokens.is_some() && !refresh_dead && self.app_key().await?.is_some();
        Ok(json_response(
            200,
            &json!({
                "ok": true,
                "linked": linked,
                "access_exp": tokens.as_ref().and_then(|t| t.access_exp).unwrap_or(0),
                "refresh_exp": tokens.as_ref().and_then(|t| t.refresh_exp).unwrap_or(0),
            }),
        ))
    }

    /// Rooms from the KV cache, or fetched from Hue and cached.
    async fn rooms(&self) -> Result<Vec<RoomInfo>, Error> {
        if let Some(s) = self.kv.get(KEY_ROOMS).await?
            && let Ok(rooms) = serde_json::from_str::<Vec<RoomInfo>>(&s)
        {
            return Ok(rooms);
        }
        let rooms = self.hue(Method::Get, "resource/room", None).await?;
        let lights = self.hue(Method::Get, "resource/light", None).await?;
        // Devices that own at least one light with colour temperature.
        let ct_devices: Vec<&str> = lights
            .iter()
            .filter(|l| l.get("color_temperature").is_some())
            .filter_map(|l| str_at(l, "/owner/rid"))
            .collect();
        let mut infos: Vec<RoomInfo> = rooms
            .iter()
            .filter_map(|r| {
                let id = str_at(r, "/id")?;
                let g = r
                    .get("services")?
                    .as_array()?
                    .iter()
                    .find(|s| str_at(s, "/rtype") == Some("grouped_light"))
                    .and_then(|s| str_at(s, "/rid"))?;
                let ct = r
                    .get("children")
                    .and_then(Value::as_array)
                    .is_some_and(|cs| {
                        cs.iter()
                            .filter_map(|c| str_at(c, "/rid"))
                            .any(|rid| ct_devices.contains(&rid))
                    });
                Some(RoomInfo {
                    id: id.to_string(),
                    n: truncate(str_at(r, "/metadata/name").unwrap_or("")),
                    g: g.to_string(),
                    ct,
                })
            })
            .collect();
        infos.sort_by_cached_key(|r| (r.n.to_lowercase(), r.id.clone()));
        infos.truncate(ROOMS_MAX);
        let s = serde_json::to_string(&infos).map_err(|e| Error::Internal(e.to_string()))?;
        self.kv.put(KEY_ROOMS, &s, Some(CACHE_TTL_S)).await?;
        Ok(infos)
    }

    /// Drop the rooms cache and every cached scene list, so the watch's
    /// next refresh sees fresh ids.
    pub(crate) async fn invalidate_caches(&self) -> Result<(), Error> {
        if let Some(s) = self.kv.get(KEY_ROOMS).await?
            && let Ok(rooms) = serde_json::from_str::<Vec<RoomInfo>>(&s)
        {
            for r in rooms {
                self.kv.delete(&format!("cache:scenes:{}", r.id)).await?;
            }
        }
        self.kv.delete(KEY_ROOMS).await?;
        Ok(())
    }

    /// A Hue 404 means our cached ids are stale.
    async fn hue_or_invalidate(
        &self,
        method: Method,
        path: &str,
        body: Option<Value>,
    ) -> Result<Vec<Value>, Error> {
        let r = self.hue(method, path, body).await;
        if matches!(r, Err(Error::NotFound)) {
            self.invalidate_caches().await?;
        }
        r
    }

    async fn room(&self, id: &str) -> Result<RoomInfo, Error> {
        self.rooms()
            .await?
            .into_iter()
            .find(|r| r.id == id)
            .ok_or(Error::NotFound)
    }

    async fn list_rooms(&self) -> Result<Response, Error> {
        let rooms = self.rooms().await?;
        let groups = self
            .hue(Method::Get, "resource/grouped_light", None)
            .await?;
        let out: Vec<Value> = rooms
            .iter()
            .map(|r| {
                let gl = groups
                    .iter()
                    .find(|g| str_at(g, "/id") == Some(r.g.as_str()));
                json!({
                    "id": r.id,
                    "n": r.n,
                    "on": gl.is_some_and(on),
                    "b": gl.map_or(100, brightness),
                    "ct": r.ct,
                })
            })
            .collect();
        Ok(json_response(200, &json!({ "rooms": out })))
    }

    async fn get_room(&self, id: &str) -> Result<Response, Error> {
        let room = self.room(id).await?;
        let data = self
            .hue_or_invalidate(
                Method::Get,
                &format!("resource/grouped_light/{}", room.g),
                None,
            )
            .await?;
        let gl = data
            .first()
            .ok_or_else(|| Error::HueError("empty grouped_light".into()))?;
        Ok(json_response(
            200,
            &json!({"on": on(gl), "b": brightness(gl)}),
        ))
    }

    async fn set_state(&self, id: &str, body: &[u8]) -> Result<Response, Error> {
        let b: StateBody = serde_json::from_slice(body).map_err(|_| Error::BadRequest)?;
        if b.on.is_none() && b.b.is_none() && b.ct.is_none() {
            return Err(Error::BadRequest);
        }
        if b.b.is_some_and(|v| v > 100)
            || b.ct.is_some_and(|v| !(153..=500).contains(&v))
            || b.tms.is_some_and(|v| !(0..=2000).contains(&v))
        {
            return Err(Error::BadRequest);
        }
        let room = self.room(id).await?;
        if !self.limiter.allow(id, self.clock.now_ms()) {
            return Err(Error::SlowDown);
        }
        let mut put = serde_json::Map::new();
        if let Some(v) = b.on {
            put.insert("on".into(), json!({"on": v}));
        }
        if let Some(v) = b.b {
            put.insert("dimming".into(), json!({"brightness": v.max(1)}));
        }
        if let Some(v) = b.ct {
            put.insert("color_temperature".into(), json!({"mirek": v}));
        }
        put.insert(
            "dynamics".into(),
            json!({"duration": b.tms.unwrap_or(DEFAULT_TRANSITION_MS)}),
        );
        self.hue_or_invalidate(
            Method::Put,
            &format!("resource/grouped_light/{}", room.g),
            Some(Value::Object(put)),
        )
        .await?;
        Ok(ok())
    }

    async fn list_scenes(&self, id: &str) -> Result<Response, Error> {
        self.room(id).await?;
        let key = format!("cache:scenes:{id}");
        let cached = self
            .kv
            .get(&key)
            .await?
            .and_then(|s| serde_json::from_str::<Vec<SceneInfo>>(&s).ok());
        let scenes: Vec<SceneInfo> = match cached {
            Some(scenes) => scenes,
            None => {
                let data = self.hue(Method::Get, "resource/scene", None).await?;
                let mut scenes: Vec<SceneInfo> = data
                    .iter()
                    .filter(|s| str_at(s, "/group/rid") == Some(id))
                    .filter_map(|s| {
                        Some(SceneInfo {
                            id: str_at(s, "/id")?.to_string(),
                            n: truncate(str_at(s, "/metadata/name")?),
                        })
                    })
                    .collect();
                scenes.sort_by_cached_key(|s| (s.n.to_lowercase(), s.n.clone()));
                scenes.truncate(SCENES_MAX);
                let s =
                    serde_json::to_string(&scenes).map_err(|e| Error::Internal(e.to_string()))?;
                self.kv.put(&key, &s, Some(CACHE_TTL_S)).await?;
                scenes
            }
        };
        Ok(json_response(200, &json!({ "scenes": scenes })))
    }

    async fn recall_scene(&self, id: &str) -> Result<Response, Error> {
        // Ids go into a URL path: accept only UUID-like characters.
        if id.is_empty() || !id.chars().all(|c| c.is_ascii_alphanumeric() || c == '-') {
            return Err(Error::NotFound);
        }
        self.hue_or_invalidate(
            Method::Put,
            &format!("resource/scene/{id}"),
            Some(json!({"recall": {"action": "active"}})),
        )
        .await?;
        Ok(ok())
    }
}

/// Whether a request URL is acceptable: HTTPS, or plain HTTP to localhost
/// (local dev).
pub fn transport_allowed(scheme: &str, host: &str) -> bool {
    scheme == "https" || matches!(host, "localhost" | "127.0.0.1" | "[::1]")
}
