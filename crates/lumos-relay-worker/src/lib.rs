//! Cloudflare Worker wiring for the Lumos relay. All logic lives in
//! `lumos-relay-core`; this file adapts workers-rs types to its traits.

use std::time::Duration;

use futures_util::future::{Either, select};
use lumos_relay_core as core;
use lumos_relay_core::{Config, RateLimiter, Relay};
use worker::{
    Context, Date, Delay, Env, Fetch, Headers, KvStore, Request, RequestInit, Response, Result,
    ScheduleContext, ScheduledEvent, console_error, console_log, event, js_sys,
};

const KV_BINDING: &str = "LUMOS";

thread_local! {
    /// Per-room rate limit state lives as long as the isolate does.
    static LIMITER: RateLimiter = RateLimiter::default();
}

struct WorkerHttp;

fn to_worker_method(m: core::Method) -> worker::Method {
    match m {
        core::Method::Get | core::Method::Other => worker::Method::Get,
        core::Method::Post => worker::Method::Post,
        core::Method::Put => worker::Method::Put,
        core::Method::Delete => worker::Method::Delete,
    }
}

fn from_worker_method(m: worker::Method) -> core::Method {
    match m {
        worker::Method::Get => core::Method::Get,
        worker::Method::Post => core::Method::Post,
        worker::Method::Put => core::Method::Put,
        worker::Method::Delete => core::Method::Delete,
        _ => core::Method::Other,
    }
}

fn transport(e: worker::Error) -> core::HttpError {
    core::HttpError::Transport(e.to_string())
}

impl core::Http for WorkerHttp {
    async fn send(
        &self,
        req: core::HttpRequest,
    ) -> std::result::Result<core::HttpResponse, core::HttpError> {
        let headers = Headers::new();
        for (k, v) in &req.headers {
            headers.append(k, v).map_err(transport)?;
        }
        let mut init = RequestInit::new();
        init.with_method(to_worker_method(req.method))
            .with_headers(headers);
        if !req.body.is_empty() {
            init.with_body(Some(js_sys::Uint8Array::from(req.body.as_slice()).into()));
        }
        let request = Request::new_with_init(&req.url, &init).map_err(transport)?;
        let fetch = Fetch::Request(request);
        let fetch_fut = std::pin::pin!(fetch.send());
        let timeout = std::pin::pin!(Delay::from(Duration::from_millis(req.timeout_ms)));
        match select(fetch_fut, timeout).await {
            Either::Left((resp, _)) => {
                let mut resp = resp.map_err(transport)?;
                let body = resp.bytes().await.map_err(transport)?;
                Ok(core::HttpResponse {
                    status: resp.status_code(),
                    headers: resp.headers().entries().collect(),
                    body,
                })
            }
            Either::Right(_) => Err(core::HttpError::Timeout),
        }
    }
}

struct WorkerKv(KvStore);

fn kv_err(e: worker::KvError) -> core::KvError {
    core::KvError(e.to_string())
}

impl core::Kv for WorkerKv {
    async fn get(&self, key: &str) -> std::result::Result<Option<String>, core::KvError> {
        self.0.get(key).text().await.map_err(kv_err)
    }

    async fn put(
        &self,
        key: &str,
        value: &str,
        ttl_secs: Option<u64>,
    ) -> std::result::Result<(), core::KvError> {
        let mut b = self.0.put(key, value).map_err(kv_err)?;
        if let Some(t) = ttl_secs {
            // Workers KV rejects TTLs under 60 s.
            b = b.expiration_ttl(t.max(60));
        }
        b.execute().await.map_err(kv_err)
    }

    async fn delete(&self, key: &str) -> std::result::Result<(), core::KvError> {
        self.0.delete(key).await.map_err(kv_err)
    }
}

struct WorkerClock;

impl core::Clock for WorkerClock {
    fn now_ms(&self) -> u64 {
        Date::now().as_millis()
    }
}

struct WebCryptoRng;

impl core::Rng for WebCryptoRng {
    fn hex(&self, n_bytes: usize) -> std::result::Result<String, core::RngError> {
        let mut buf = vec![0u8; n_bytes];
        getrandom::getrandom(&mut buf).map_err(|e| core::RngError(e.to_string()))?;
        Ok(buf.iter().map(|b| format!("{b:02x}")).collect())
    }
}

fn secret(env: &Env, name: &str) -> Result<String> {
    Ok(env.secret(name)?.to_string())
}

fn build(env: &Env) -> Result<Relay<WorkerHttp, WorkerKv, WorkerClock, WebCryptoRng>> {
    let mut cfg = Config::new(
        secret(env, "HUE_CLIENT_ID")?,
        secret(env, "HUE_CLIENT_SECRET")?,
        secret(env, "DEVICE_KEY")?,
        secret(env, "SETUP_KEY")?,
    );
    cfg.hue_app_key = secret(env, "HUE_APP_KEY").ok().filter(|k| !k.is_empty());
    let relay = Relay::new(
        cfg,
        WorkerHttp,
        WorkerKv(env.kv(KV_BINDING)?),
        WorkerClock,
        WebCryptoRng,
    )
    .with_limiter(LIMITER.with(RateLimiter::clone));
    Ok(relay)
}

#[event(fetch)]
async fn fetch(mut req: Request, env: Env, _ctx: Context) -> Result<Response> {
    let started = Date::now().as_millis();
    let url = req.url()?;
    let path = url.path().to_string();
    let target = match url.query() {
        Some(q) => format!("{path}?{q}"),
        None => path.clone(),
    };
    if !core::transport_allowed(url.scheme(), url.host_str().unwrap_or("")) {
        let headers = Headers::new();
        headers.append("content-type", "application/json")?;
        return Ok(
            Response::from_bytes(br#"{"ok":false,"err":"bad_request"}"#.to_vec())?
                .with_status(400)
                .with_headers(headers),
        );
    }
    let body = req.bytes().await?;
    let core_req = core::Request {
        method: from_worker_method(req.method()),
        target,
        headers: req.headers().entries().collect(),
        body,
    };
    let resp = build(&env)?.handle(core_req).await;

    // Path, status and duration only: never query strings, tokens or keys.
    console_log!(
        "{} {} {}ms",
        path,
        resp.status,
        Date::now().as_millis().saturating_sub(started)
    );

    let headers = Headers::new();
    for (k, v) in &resp.headers {
        headers.append(k, v)?;
    }
    Ok(Response::from_bytes(resp.body)?
        .with_status(resp.status)
        .with_headers(headers))
}

#[event(scheduled)]
async fn scheduled(_event: ScheduledEvent, env: Env, _ctx: ScheduleContext) {
    match build(&env) {
        Ok(relay) => match relay.scheduled().await {
            Ok(()) => console_log!("cron refresh ok"),
            Err(e) => console_error!("cron refresh failed: {}", e.code()),
        },
        Err(e) => console_error!("cron setup failed: {e}"),
    }
}
