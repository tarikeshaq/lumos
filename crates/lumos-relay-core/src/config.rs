pub const DEFAULT_HUE_BASE: &str = "https://api.meethue.com";

/// Relay configuration, read from Worker secrets (or dev flags).
#[derive(Clone)]
pub struct Config {
    pub hue_client_id: String,
    pub hue_client_secret: String,
    pub device_key: String,
    pub setup_key: String,
    /// If set, skip application-key creation and use this key (spec open
    /// question 5 fallback).
    pub hue_app_key: Option<String>,
    /// Base URL of Hue's cloud, without a trailing slash.
    pub hue_base: String,
}

impl Config {
    pub fn new(
        hue_client_id: impl Into<String>,
        hue_client_secret: impl Into<String>,
        device_key: impl Into<String>,
        setup_key: impl Into<String>,
    ) -> Self {
        Self {
            hue_client_id: hue_client_id.into(),
            hue_client_secret: hue_client_secret.into(),
            device_key: device_key.into(),
            setup_key: setup_key.into(),
            hue_app_key: None,
            hue_base: DEFAULT_HUE_BASE.to_string(),
        }
    }
}
