use thiserror::Error;

use crate::traits::{HttpError, KvError, RngError};

/// Relay errors. Each maps to one row of the spec's errors table.
/// Messages must never contain tokens or keys.
#[derive(Debug, Error)]
pub enum Error {
    #[error("bad request")]
    BadRequest,
    #[error("bad key")]
    BadKey,
    #[error("not found")]
    NotFound,
    #[error("slow down")]
    SlowDown,
    #[error("hue error: {0}")]
    HueError(String),
    #[error("re-link required")]
    Reauth,
    #[error("hue timeout")]
    HueTimeout,
    /// Relay-side failure (KV, RNG). Not in the spec table; returned as 500.
    #[error("internal: {0}")]
    Internal(String),
}

impl Error {
    pub fn status(&self) -> u16 {
        match self {
            Self::BadRequest => 400,
            Self::BadKey => 401,
            Self::NotFound => 404,
            Self::SlowDown => 429,
            Self::HueError(_) => 502,
            Self::Reauth => 503,
            Self::HueTimeout => 504,
            Self::Internal(_) => 500,
        }
    }

    pub fn code(&self) -> &'static str {
        match self {
            Self::BadRequest => "bad_request",
            Self::BadKey => "bad_key",
            Self::NotFound => "not_found",
            Self::SlowDown => "slow_down",
            Self::HueError(_) => "hue_error",
            Self::Reauth => "reauth",
            Self::HueTimeout => "hue_timeout",
            Self::Internal(_) => "internal",
        }
    }
}

impl From<HttpError> for Error {
    fn from(e: HttpError) -> Self {
        match e {
            HttpError::Timeout => Self::HueTimeout,
            HttpError::Transport(m) => Self::HueError(m),
        }
    }
}

impl From<KvError> for Error {
    fn from(e: KvError) -> Self {
        Self::Internal(e.to_string())
    }
}

impl From<RngError> for Error {
    fn from(e: RngError) -> Self {
        Self::Internal(e.to_string())
    }
}
