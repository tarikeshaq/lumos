//! Seams for everything the relay talks to. Futures are deliberately not
//! `Send`: the Worker runtime is single-threaded wasm.

use std::future::Future;

use thiserror::Error;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Method {
    Get,
    Post,
    Put,
    Delete,
    Other,
}

impl Method {
    pub fn parse(s: &str) -> Self {
        match s.to_ascii_uppercase().as_str() {
            "GET" => Self::Get,
            "POST" => Self::Post,
            "PUT" => Self::Put,
            "DELETE" => Self::Delete,
            _ => Self::Other,
        }
    }
}

/// An outbound HTTP request (to Hue).
#[derive(Clone, Debug)]
pub struct HttpRequest {
    pub method: Method,
    pub url: String,
    pub headers: Vec<(String, String)>,
    pub body: Vec<u8>,
    pub timeout_ms: u64,
}

#[derive(Clone, Debug)]
pub struct HttpResponse {
    pub status: u16,
    pub headers: Vec<(String, String)>,
    pub body: Vec<u8>,
}

#[derive(Debug, Error)]
pub enum HttpError {
    #[error("request timed out")]
    Timeout,
    #[error("transport error: {0}")]
    Transport(String),
}

#[derive(Debug, Error)]
#[error("kv error: {0}")]
pub struct KvError(pub String);

#[derive(Debug, Error)]
#[error("rng error: {0}")]
pub struct RngError(pub String);

pub trait Http {
    fn send(&self, req: HttpRequest) -> impl Future<Output = Result<HttpResponse, HttpError>>;
}

pub trait Kv {
    fn get(&self, key: &str) -> impl Future<Output = Result<Option<String>, KvError>>;
    fn put(
        &self,
        key: &str,
        value: &str,
        ttl_secs: Option<u64>,
    ) -> impl Future<Output = Result<(), KvError>>;
    fn delete(&self, key: &str) -> impl Future<Output = Result<(), KvError>>;
}

pub trait Clock {
    /// Milliseconds since the Unix epoch.
    fn now_ms(&self) -> u64;
}

pub trait Rng {
    /// `n_bytes` of cryptographically secure randomness, hex encoded.
    fn hex(&self, n_bytes: usize) -> Result<String, RngError>;
}

/// An inbound request to the relay.
#[derive(Clone, Debug)]
pub struct Request {
    pub method: Method,
    /// Path plus optional `?query`.
    pub target: String,
    pub headers: Vec<(String, String)>,
    pub body: Vec<u8>,
}

impl Request {
    pub fn header(&self, name: &str) -> Option<&str> {
        self.headers
            .iter()
            .find(|(k, _)| k.eq_ignore_ascii_case(name))
            .map(|(_, v)| v.as_str())
    }
}

pub type Response = HttpResponse;
