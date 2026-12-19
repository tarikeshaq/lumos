//! Native dev relay: the real relay core over an in-memory KV and a fake Hue,
//! so the watch simulator can run end to end without a Hue account.

use std::convert::Infallible;
use std::net::SocketAddr;
use std::rc::Rc;
use std::time::{SystemTime, UNIX_EPOCH};

use anyhow::Context;
use clap::Parser;
use http_body_util::{BodyExt, Full};
use hyper::body::{Bytes, Incoming};
use hyper::server::conn::http1;
use hyper::service::service_fn;
use hyper_util::rt::TokioIo;
use lumos_relay_core::testing::{FAKE_ACCESS, FAKE_APP_KEY, FakeHue, MemKv};
use lumos_relay_core::{
    Clock, Config, KEY_APPKEY, KEY_TOKENS, Method, Relay, Request, Rng, RngError, Tokens,
};
use tokio::net::TcpListener;
use tokio::task::LocalSet;

#[derive(Parser)]
#[command(about = "Lumos dev relay with a fake Hue (device key: dev)")]
struct Args {
    /// Address to listen on.
    #[arg(long, env = "LUMOS_DEV_ADDR", default_value = "127.0.0.1:8787")]
    addr: SocketAddr,
    /// Device key the watch must send.
    #[arg(long, env = "LUMOS_DEV_KEY", default_value = "dev")]
    device_key: String,
}

struct SystemClock;

impl Clock for SystemClock {
    fn now_ms(&self) -> u64 {
        SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_or(0, |d| d.as_millis() as u64)
    }
}

struct OsRng;

impl Rng for OsRng {
    fn hex(&self, n_bytes: usize) -> Result<String, RngError> {
        let mut buf = vec![0u8; n_bytes];
        getrandom::getrandom(&mut buf).map_err(|e| RngError(e.to_string()))?;
        Ok(buf.iter().map(|b| format!("{b:02x}")).collect())
    }
}

type DevRelay = Relay<FakeHue, MemKv, SystemClock, OsRng>;

async fn serve(
    relay: Rc<DevRelay>,
    req: hyper::Request<Incoming>,
) -> Result<hyper::Response<Full<Bytes>>, Infallible> {
    let (parts, body) = req.into_parts();
    let body = body
        .collect()
        .await
        .map(|b| b.to_bytes().to_vec())
        .unwrap_or_default();
    let target = parts
        .uri
        .path_and_query()
        .map_or_else(|| "/".to_string(), |p| p.as_str().to_string());
    let core_req = Request {
        method: Method::parse(parts.method.as_str()),
        target: target.clone(),
        headers: parts
            .headers
            .iter()
            .filter_map(|(k, v)| Some((k.to_string(), v.to_str().ok()?.to_string())))
            .collect(),
        body,
    };
    let resp = relay.handle(core_req).await;
    // Path only (no query): setup URLs carry keys.
    let path = target.split('?').next().unwrap_or("");
    println!("{} {} -> {}", parts.method, path, resp.status);
    let mut out = hyper::Response::builder().status(resp.status);
    for (k, v) in &resp.headers {
        out = out.header(k, v);
    }
    Ok(out
        .body(Full::new(Bytes::from(resp.body)))
        .unwrap_or_else(|_| hyper::Response::new(Full::new(Bytes::new()))))
}

#[tokio::main(flavor = "current_thread")]
async fn main() -> anyhow::Result<()> {
    let args = Args::parse();

    let hue = FakeHue::new();
    hue.set_logger(|line| println!("[hue] {line}"));

    let kv = MemKv::default();
    let now_s = SystemClock.now_ms() / 1000;
    let tokens = Tokens {
        access: FAKE_ACCESS.into(),
        refresh: "fake-refresh".into(),
        access_exp: Some(now_s + 7 * 86_400),
        refresh_exp: Some(now_s + 100 * 86_400),
    };
    kv.set(KEY_TOKENS, &serde_json::to_string(&tokens)?);
    kv.set(KEY_APPKEY, FAKE_APP_KEY);

    let cfg = Config::new("dev-client", "dev-secret", args.device_key, "dev-setup");
    let relay = Rc::new(Relay::new(cfg, hue, kv, SystemClock, OsRng));

    let listener = TcpListener::bind(args.addr)
        .await
        .with_context(|| format!("binding {}", args.addr))?;
    println!(
        "lumos dev relay on http://{} (fake Hue, pre-linked)",
        args.addr
    );

    LocalSet::new()
        .run_until(async move {
            loop {
                let (stream, _) = listener.accept().await?;
                let relay = relay.clone();
                tokio::task::spawn_local(async move {
                    let svc = service_fn(move |req| serve(relay.clone(), req));
                    if let Err(e) = http1::Builder::new()
                        .serve_connection(TokioIo::new(stream), svc)
                        .await
                    {
                        eprintln!("connection error: {e}");
                    }
                });
            }
        })
        .await
}
