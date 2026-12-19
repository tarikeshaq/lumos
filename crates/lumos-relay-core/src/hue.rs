//! Hue cloud access: token storage and refresh, and CLIP v2 calls with the
//! 401 -> refresh -> retry-once rule.

use base64::Engine;
use base64::engine::general_purpose::STANDARD;
use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::error::Error;
use crate::relay::Relay;
use crate::traits::{Clock, Http, HttpRequest, HttpResponse, Kv, Method, Rng};

pub const KEY_TOKENS: &str = "hue:tokens";
pub const KEY_APPKEY: &str = "hue:appkey";

/// Hue call timeout.
const HUE_TIMEOUT_MS: u64 = 5_000;
/// Refresh when the access token expires within this window.
const REFRESH_WINDOW_S: u64 = 5 * 60;

/// Stored Hue tokens. Expiries are unix seconds; `None` means Hue did not
/// say (we then rely on the 401 path).
#[derive(Clone, Serialize, Deserialize)]
pub struct Tokens {
    pub access: String,
    pub refresh: String,
    pub access_exp: Option<u64>,
    pub refresh_exp: Option<u64>,
}

/// A number given either as a JSON number or a numeric string.
fn num(v: &Value, key: &str) -> Option<u64> {
    match v.get(key)? {
        Value::Number(n) => n.as_u64().or_else(|| n.as_f64().map(|f| f.max(0.0) as u64)),
        Value::String(s) => s
            .trim()
            .parse::<u64>()
            .ok()
            .or_else(|| s.trim().parse::<f64>().ok().map(|f| f.max(0.0) as u64)),
        _ => None,
    }
}

impl Tokens {
    /// Parse a token endpoint response tolerantly. `prev` supplies the
    /// refresh token (and its expiry) when a refresh does not rotate it.
    pub fn from_response(v: &Value, now_s: u64, prev: Option<&Tokens>) -> Result<Self, Error> {
        let access = v
            .get("access_token")
            .and_then(Value::as_str)
            .ok_or_else(|| Error::HueError("token response without access_token".into()))?
            .to_string();
        let new_refresh = v.get("refresh_token").and_then(Value::as_str);
        let refresh = match (new_refresh, prev) {
            (Some(r), _) => r.to_string(),
            (None, Some(p)) => p.refresh.clone(),
            (None, None) => {
                return Err(Error::HueError(
                    "token response without refresh_token".into(),
                ));
            }
        };
        let access_exp = num(v, "expires_in")
            .or_else(|| num(v, "access_token_expires_in"))
            .map(|s| now_s.saturating_add(s));
        let refresh_exp = match num(v, "refresh_token_expires_in") {
            Some(s) => Some(now_s.saturating_add(s)),
            // Same refresh token: its expiry still stands. A rotated one
            // with no stated lifetime is unknown.
            None if new_refresh.is_none() => prev.and_then(|p| p.refresh_exp),
            None => None,
        };
        Ok(Self {
            access,
            refresh,
            access_exp,
            refresh_exp,
        })
    }
}

/// Percent-encoded `application/x-www-form-urlencoded` body.
fn form(pairs: &[(&str, &str)]) -> String {
    let mut s = form_urlencoded::Serializer::new(String::new());
    for (k, v) in pairs {
        s.append_pair(k, v);
    }
    s.finish()
}

impl<H: Http, K: Kv, C: Clock, R: Rng> Relay<H, K, C, R> {
    pub(crate) fn now_s(&self) -> u64 {
        self.clock.now_ms() / 1000
    }

    pub(crate) async fn load_tokens(&self) -> Result<Option<Tokens>, Error> {
        match self.kv.get(KEY_TOKENS).await? {
            Some(s) => Ok(serde_json::from_str(&s).ok()),
            None => Ok(None),
        }
    }

    pub(crate) async fn save_tokens(&self, t: &Tokens) -> Result<(), Error> {
        let s = serde_json::to_string(t).map_err(|e| Error::Internal(e.to_string()))?;
        self.kv.put(KEY_TOKENS, &s, None).await?;
        Ok(())
    }

    pub(crate) async fn app_key(&self) -> Result<Option<String>, Error> {
        if let Some(k) = &self.cfg.hue_app_key {
            return Ok(Some(k.clone()));
        }
        Ok(self.kv.get(KEY_APPKEY).await?)
    }

    /// POST to Hue's token endpoint with Basic client auth.
    pub(crate) async fn token_request(
        &self,
        pairs: &[(&str, &str)],
    ) -> Result<HttpResponse, Error> {
        let basic = STANDARD.encode(format!(
            "{}:{}",
            self.cfg.hue_client_id, self.cfg.hue_client_secret
        ));
        let req = HttpRequest {
            method: Method::Post,
            url: format!("{}/v2/oauth2/token", self.cfg.hue_base),
            headers: vec![
                ("authorization".into(), format!("Basic {basic}")),
                (
                    "content-type".into(),
                    "application/x-www-form-urlencoded".into(),
                ),
            ],
            body: form(pairs).into_bytes(),
            timeout_ms: HUE_TIMEOUT_MS,
        };
        Ok(self.http.send(req).await?)
    }

    /// Exchange the refresh token and store the result.
    pub(crate) async fn refresh(&self, t: &Tokens) -> Result<Tokens, Error> {
        let resp = self
            .token_request(&[
                ("grant_type", "refresh_token"),
                ("refresh_token", &t.refresh),
            ])
            .await?;
        if (400..500).contains(&resp.status) {
            // Another request may have rotated the refresh token while this
            // one was in flight: if the stored one changed, use it.
            if let Some(stored) = self.load_tokens().await?
                && stored.refresh != t.refresh
            {
                return Ok(stored);
            }
            return Err(if matches!(resp.status, 400 | 401) {
                Error::Reauth
            } else {
                Error::HueError(format!("token endpoint {}", resp.status))
            });
        }
        if !(200..300).contains(&resp.status) {
            return Err(Error::HueError(format!("token endpoint {}", resp.status)));
        }
        let v: Value = serde_json::from_slice(&resp.body)
            .map_err(|_| Error::HueError("token endpoint returned non-JSON".into()))?;
        let new = Tokens::from_response(&v, self.now_s(), Some(t))?;
        self.save_tokens(&new).await?;
        Ok(new)
    }

    /// Tokens valid for at least the refresh window, refreshing if needed.
    async fn fresh_tokens(&self) -> Result<Tokens, Error> {
        let t = self.load_tokens().await?.ok_or(Error::Reauth)?;
        let now = self.now_s();
        if t.access_exp.is_some_and(|e| e <= now + REFRESH_WINDOW_S) {
            if t.refresh_exp.is_some_and(|e| e <= now) {
                return Err(Error::Reauth);
            }
            return match self.refresh(&t).await {
                // Transient failure: the current access token still works.
                Err(Error::HueTimeout | Error::HueError(_))
                    if t.access_exp.is_some_and(|e| e > now) =>
                {
                    Ok(t)
                }
                r => r,
            };
        }
        Ok(t)
    }

    /// Daily cron: refresh when the access token expires within `window_s`.
    pub(crate) async fn refresh_if_expiring(&self, window_s: u64) -> Result<(), Error> {
        let Some(t) = self.load_tokens().await? else {
            return Ok(());
        };
        if t.access_exp.is_none_or(|e| e <= self.now_s() + window_s) {
            self.refresh(&t).await?;
        }
        Ok(())
    }

    async fn call(
        &self,
        access: &str,
        app_key: &str,
        method: Method,
        path: &str,
        body: Option<&Value>,
    ) -> Result<HttpResponse, Error> {
        let mut headers = vec![
            ("authorization".to_string(), format!("Bearer {access}")),
            ("hue-application-key".to_string(), app_key.to_string()),
        ];
        let body = match body {
            Some(b) => {
                headers.push(("content-type".into(), "application/json".into()));
                serde_json::to_vec(b).map_err(|e| Error::Internal(e.to_string()))?
            }
            None => Vec::new(),
        };
        let req = HttpRequest {
            method,
            url: format!("{}/route/clip/v2/{}", self.cfg.hue_base, path),
            headers,
            body,
            timeout_ms: HUE_TIMEOUT_MS,
        };
        Ok(self.http.send(req).await?)
    }

    /// One CLIP v2 call. `path` is relative to `/route/clip/v2/`, for example
    /// `resource/room`. Returns the `data` array.
    pub(crate) async fn hue(
        &self,
        method: Method,
        path: &str,
        body: Option<Value>,
    ) -> Result<Vec<Value>, Error> {
        let tokens = self.fresh_tokens().await?;
        let key = self.app_key().await?.ok_or(Error::Reauth)?;
        let mut resp = self
            .call(&tokens.access, &key, method, path, body.as_ref())
            .await?;
        if resp.status == 401 {
            let t = self.refresh(&tokens).await?;
            resp = self
                .call(&t.access, &key, method, path, body.as_ref())
                .await?;
        }
        parse_clip(&resp)
    }
}

fn parse_clip(resp: &HttpResponse) -> Result<Vec<Value>, Error> {
    match resp.status {
        200..=299 => {}
        401 => return Err(Error::Reauth),
        404 => return Err(Error::NotFound),
        s => return Err(Error::HueError(format!("hue status {s}"))),
    }
    let v: Value = serde_json::from_slice(&resp.body)
        .map_err(|_| Error::HueError("hue returned non-JSON".into()))?;
    if v.get("errors")
        .and_then(Value::as_array)
        .is_some_and(|e| !e.is_empty())
    {
        return Err(Error::HueError("hue reported errors".into()));
    }
    Ok(v.get("data")
        .and_then(Value::as_array)
        .cloned()
        .unwrap_or_default())
}
