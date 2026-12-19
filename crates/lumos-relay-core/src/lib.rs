//! Host-agnostic Lumos relay. Hosts supply `Http`, `Kv`, `Clock` and `Rng`
//! and call [`Relay::handle`] / [`Relay::scheduled`].

mod config;
mod error;
mod hue;
mod relay;
mod setup;
mod traits;

#[cfg(any(test, feature = "testing"))]
pub mod testing;
#[cfg(test)]
mod tests;

pub use config::{Config, DEFAULT_HUE_BASE};
pub use error::Error;
pub use hue::{KEY_APPKEY, KEY_TOKENS, Tokens};
pub use relay::{RateLimiter, Relay, transport_allowed};
pub use traits::{
    Clock, Http, HttpError, HttpRequest, HttpResponse, Kv, KvError, Method, Request, Response, Rng,
    RngError,
};
