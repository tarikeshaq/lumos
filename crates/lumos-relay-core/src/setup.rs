//! One-time Hue linking: `/setup` and `/oauth/callback`.

use serde_json::{Value, json};

use crate::error::Error;
use crate::hue::{KEY_APPKEY, Tokens};
use crate::relay::{Relay, html_response, key_matches, query_param};
use crate::traits::{Clock, Http, HttpRequest, Kv, Method, Response, Rng};

const STATE_TTL_S: u64 = 600;
const LINKED_PAGE: &str = "<!doctype html><meta charset=utf-8>\
<meta name=viewport content=\"width=device-width,initial-scale=1\">\
<title>Linked</title><body style=\"font:20px sans-serif;margin:3em\">Linked. You can close this tab.";

fn state_key(state: &str) -> String {
    format!("oauth:state:{state}")
}

impl<H: Http, K: Kv, C: Clock, R: Rng> Relay<H, K, C, R> {
    pub(crate) async fn setup(&self, query: &str) -> Result<Response, Error> {
        let given = query_param(query, "key").unwrap_or_default();
        if !key_matches(&given, &self.cfg.setup_key) {
            return Err(Error::BadKey);
        }
        let state = self.rng.hex(16)?;
        self.kv
            .put(&state_key(&state), "1", Some(STATE_TTL_S))
            .await?;
        let q = form_urlencoded::Serializer::new(String::new())
            .append_pair("client_id", &self.cfg.hue_client_id)
            .append_pair("response_type", "code")
            .append_pair("state", &state)
            .finish();
        Ok(Response {
            status: 302,
            headers: vec![(
                "location".into(),
                format!("{}/v2/oauth2/authorize?{q}", self.cfg.hue_base),
            )],
            body: Vec::new(),
        })
    }

    pub(crate) async fn oauth_callback(&self, query: &str) -> Result<Response, Error> {
        let (Some(code), Some(state)) = (query_param(query, "code"), query_param(query, "state"))
        else {
            return Err(Error::BadRequest);
        };
        // State is single use: delete it whatever happens next.
        let key = state_key(&state);
        let known = self.kv.get(&key).await?.is_some();
        self.kv.delete(&key).await?;
        if !known {
            return Err(Error::BadRequest);
        }

        let resp = self
            .token_request(&[("grant_type", "authorization_code"), ("code", &code)])
            .await?;
        if !(200..300).contains(&resp.status) {
            return Err(Error::HueError(format!("token endpoint {}", resp.status)));
        }
        let v: Value = serde_json::from_slice(&resp.body)
            .map_err(|_| Error::HueError("token endpoint returned non-JSON".into()))?;
        let tokens = Tokens::from_response(&v, self.now_s(), None)?;
        self.save_tokens(&tokens).await?;

        if self.cfg.hue_app_key.is_none() {
            let app_key = self.create_app_key(&tokens.access).await?;
            self.kv.put(KEY_APPKEY, &app_key, None).await?;
        }
        self.invalidate_caches().await?;
        Ok(html_response(200, LINKED_PAGE))
    }

    /// Press the virtual link button, then register an application key.
    async fn create_app_key(&self, access: &str) -> Result<String, Error> {
        let base = &self.cfg.hue_base;
        let call = |method, url: String, body: Value| HttpRequest {
            method,
            url,
            headers: vec![
                ("authorization".into(), format!("Bearer {access}")),
                ("content-type".into(), "application/json".into()),
            ],
            body: body.to_string().into_bytes(),
            timeout_ms: 5_000,
        };
        let r = self
            .http
            .send(call(
                Method::Put,
                format!("{base}/route/api/0/config"),
                json!({"linkbutton": true}),
            ))
            .await?;
        if !(200..300).contains(&r.status) {
            return Err(Error::HueError(format!("link button {}", r.status)));
        }
        let r = self
            .http
            .send(call(
                Method::Post,
                format!("{base}/route/api"),
                json!({"devicetype": "lumos#relay"}),
            ))
            .await?;
        if !(200..300).contains(&r.status) {
            return Err(Error::HueError(format!("app key {}", r.status)));
        }
        let v: Value = serde_json::from_slice(&r.body)
            .map_err(|_| Error::HueError("app key response not JSON".into()))?;
        v.pointer("/0/success/username")
            .and_then(Value::as_str)
            .map(str::to_string)
            .ok_or_else(|| Error::HueError("no username in app key response".into()))
    }
}
