use std::future::Future;
use std::pin::pin;
use std::task::{Context, Poll, Waker};

use serde_json::{Value, json};

use crate::testing::{
    FAKE_ACCESS, FAKE_APP_KEY, FAKE_REFRESH, FakeHue, ManualClock, MemKv, ScriptedHttp, SeqRng,
};
use crate::*;

const NOW_MS: u64 = 1_800_000_000_000;
const NOW_S: u64 = NOW_MS / 1000;

/// Fakes never yield, so a poll loop is a complete executor.
fn block_on<F: Future>(f: F) -> F::Output {
    let mut f = pin!(f);
    let mut cx = Context::from_waker(Waker::noop());
    loop {
        if let Poll::Ready(v) = f.as_mut().poll(&mut cx) {
            return v;
        }
    }
}

fn cfg() -> Config {
    Config::new("cid", "csecret", "devkey", "setupkey")
}

struct Env<H: Http> {
    relay: Relay<H, MemKv, ManualClock, SeqRng>,
    kv: MemKv,
    clock: ManualClock,
}

fn env_with<H: Http>(http: H, cfg: Config) -> Env<H> {
    let kv = MemKv::default();
    let clock = ManualClock::new(NOW_MS);
    Env {
        relay: Relay::new(cfg, http, kv.clone(), clock.clone(), SeqRng::default()),
        kv,
        clock,
    }
}

fn seed_tokens(kv: &MemKv, access: &str, access_exp: Option<u64>, refresh_exp: Option<u64>) {
    let t = Tokens {
        access: access.into(),
        refresh: "old-refresh".into(),
        access_exp,
        refresh_exp,
    };
    kv.set(KEY_TOKENS, &serde_json::to_string(&t).unwrap());
    kv.set(KEY_APPKEY, FAKE_APP_KEY);
}

/// Linked relay in front of the stateful fake Hue.
fn linked() -> (Env<FakeHue>, FakeHue) {
    let hue = FakeHue::new();
    let env = env_with(hue.clone(), cfg());
    seed_tokens(
        &env.kv,
        FAKE_ACCESS,
        Some(NOW_S + 86_400),
        Some(NOW_S + 900_000),
    );
    (env, hue)
}

/// Linked relay with a scripted Hue.
fn scripted() -> (Env<ScriptedHttp>, ScriptedHttp) {
    let http = ScriptedHttp::default();
    let env = env_with(http.clone(), cfg());
    seed_tokens(&env.kv, "acc", Some(NOW_S + 86_400), Some(NOW_S + 900_000));
    (env, http)
}

fn req(method: Method, target: &str, key: Option<&str>, body: &str) -> Request {
    Request {
        method,
        target: target.into(),
        headers: key
            .map(|k| vec![("Authorization".into(), format!("Bearer {k}"))])
            .unwrap_or_default(),
        body: body.as_bytes().to_vec(),
    }
}

fn call<H: Http>(env: &Env<H>, method: Method, target: &str, body: &str) -> (u16, Value) {
    let r = block_on(env.relay.handle(req(method, target, Some("devkey"), body)));
    let v = serde_json::from_slice(&r.body).unwrap_or(Value::Null);
    (r.status, v)
}

fn get<H: Http>(env: &Env<H>, target: &str) -> (u16, Value) {
    call(env, Method::Get, target, "")
}

fn post<H: Http>(env: &Env<H>, target: &str, body: &str) -> (u16, Value) {
    call(env, Method::Post, target, body)
}

fn err(status: u16, code: &str) -> (u16, Value) {
    (status, json!({"ok": false, "err": code}))
}

fn clip(data: Value) -> String {
    json!({"errors": [], "data": data}).to_string()
}

fn cache_rooms(env: &Env<ScriptedHttp>, ids: &[(&str, &str)]) {
    let rooms: Vec<Value> = ids
        .iter()
        .map(|(id, name)| json!({"id": id, "n": name, "g": format!("g-{id}"), "ct": true}))
        .collect();
    env.kv.set("cache:rooms", &Value::Array(rooms).to_string());
}

// ---- watch endpoints, happy paths ----

#[test]
fn rooms_list_and_cache() {
    let (env, hue) = linked();
    let (status, v) = get(&env, "/v1/rooms");
    assert_eq!(status, 200);
    assert_eq!(
        v,
        json!({"rooms":[
            {"id":"room-bedroom","n":"Bedroom","on":true,"b":20,"ct":true},
            {"id":"room-living","n":"Living room","on":true,"b":62,"ct":true},
            {"id":"room-office","n":"Office","on":false,"b":40,"ct":false},
        ]})
    );
    assert_eq!(env.kv.ttl_of("cache:rooms"), Some(Some(600)));
    assert_eq!(hue.calls().len(), 3); // room, light, grouped_light
}

#[test]
fn rooms_cache_hit_skips_hue_but_state_is_live() {
    let (env, hue) = linked();
    get(&env, "/v1/rooms");
    hue.clear_calls();
    let (_, v) = get(&env, "/v1/rooms");
    assert_eq!(v["rooms"][1]["b"], 62);

    assert_eq!(
        hue.calls(),
        vec!["Get /route/clip/v2/resource/grouped_light"]
    );
}

#[test]
fn room_get() {
    let (env, _) = linked();
    assert_eq!(
        get(&env, "/v1/rooms/room-living"),
        (200, json!({"on":true,"b":62}))
    );
    assert_eq!(
        get(&env, "/v1/rooms/room-office"),
        (200, json!({"on":false,"b":40}))
    );
}

#[test]
fn state_post_changes_hue_and_reads_back() {
    let (env, hue) = linked();
    assert_eq!(
        post(&env, "/v1/rooms/room-living/state", r#"{"b":30}"#),
        (200, json!({"ok":true}))
    );
    assert_eq!(
        get(&env, "/v1/rooms/room-living").1,
        json!({"on":true,"b":30})
    );
    assert_eq!(hue.room_state("room-living"), Some((true, 30.0)));
    assert!(hue.commands()[0].contains(r#""dynamics":{"duration":400}"#));
}

#[test]
fn state_body_includes_only_changed_parts() {
    let (env, http) = scripted();
    cache_rooms(&env, &[("r1", "Room")]);
    http.push_json(200, &clip(json!([])));
    http.push_json(200, &clip(json!([])));
    post(
        &env,
        "/v1/rooms/r1/state",
        r#"{"on":true,"b":0,"ct":370,"tms":100}"#,
    );
    env.clock.advance_ms(1000);
    post(&env, "/v1/rooms/r1/state", r#"{"on":false}"#);
    let reqs = http.requests();
    let body = |i: usize| serde_json::from_slice::<Value>(&reqs[i].body).unwrap();
    assert_eq!(
        body(0),
        json!({"on":{"on":true},"dimming":{"brightness":1},"color_temperature":{"mirek":370},"dynamics":{"duration":100}})
    );
    assert_eq!(
        body(1),
        json!({"on":{"on":false},"dynamics":{"duration":400}})
    );
    assert_eq!(reqs[0].method, Method::Put);
    assert_eq!(
        reqs[0].url,
        "https://api.meethue.com/route/clip/v2/resource/grouped_light/g-r1"
    );
    let h = |name: &str| {
        reqs[0]
            .headers
            .iter()
            .find(|(k, _)| k == name)
            .unwrap()
            .1
            .clone()
    };
    assert_eq!(h("authorization"), "Bearer acc");
    assert_eq!(h("hue-application-key"), FAKE_APP_KEY);
}

#[test]
fn scenes_sorted_cached_and_recall() {
    let (env, hue) = linked();
    let (status, v) = get(&env, "/v1/rooms/room-living/scenes");
    assert_eq!(status, 200);
    let names: Vec<&str> = v["scenes"]
        .as_array()
        .unwrap()
        .iter()
        .map(|s| s["n"].as_str().unwrap())
        .collect();
    assert_eq!(names, ["Concentrate", "Energize", "Nightlight", "Relax"]);
    assert_eq!(env.kv.ttl_of("cache:scenes:room-living"), Some(Some(600)));

    hue.clear_calls();
    assert_eq!(get(&env, "/v1/rooms/room-living/scenes").1, v);
    assert!(hue.calls().is_empty(), "scene cache hit must not call Hue");

    let id = v["scenes"][3]["id"].as_str().unwrap().to_string(); // Relax
    assert_eq!(
        post(&env, &format!("/v1/scenes/{id}/recall"), ""),
        (200, json!({"ok":true}))
    );
    assert_eq!(hue.room_state("room-living"), Some((true, 40.0)));
}

#[test]
fn scenes_capped_at_20_and_names_truncated() {
    let (env, http) = scripted();
    cache_rooms(&env, &[("r1", "Room")]);
    let mut scenes: Vec<Value> = (0..25)
        .map(|i| json!({"id": format!("s{i}"), "metadata": {"name": format!("Scene {i:02}")}, "group": {"rid": "r1"}}))
        .collect();
    scenes.push(json!({"id": "other", "metadata": {"name": "Aaa"}, "group": {"rid": "r2"}}));
    scenes
        .push(json!({"id": "long", "metadata": {"name": "é".repeat(40)}, "group": {"rid": "r1"}}));
    http.push_json(200, &clip(Value::Array(scenes)));
    let (_, v) = get(&env, "/v1/rooms/r1/scenes");
    let list = v["scenes"].as_array().unwrap();
    assert_eq!(list.len(), 20);
    assert_eq!(list[0]["n"], "Scene 00");
    assert!(list.iter().all(|s| s["id"] != "other"));
}

#[test]
fn room_names_truncated_char_safe() {
    let (env, http) = scripted();
    let name = "é".repeat(40);
    http.push_json(
        200,
        &clip(json!([{"id":"r1","metadata":{"name":name},"children":[],"services":[{"rid":"g1","rtype":"grouped_light"}]}])),
    );
    http.push_json(200, &clip(json!([])));
    http.push_json(200, &clip(json!([{"id":"g1","on":{"on":true}}])));
    let (_, v) = get(&env, "/v1/rooms");
    assert_eq!(v["rooms"][0]["n"].as_str().unwrap().chars().count(), 24);
    // No dimming reported: brightness defaults to 100.
    assert_eq!(v["rooms"][0]["b"], 100);
    assert_eq!(v["rooms"][0]["ct"], false);
}

#[test]
fn health_reports_link_status() {
    let env = env_with(FakeHue::new(), cfg());
    assert_eq!(
        get(&env, "/v1/health").1,
        json!({"ok":true,"linked":false,"access_exp":0,"refresh_exp":0})
    );
    seed_tokens(&env.kv, "a", Some(NOW_S + 111), Some(NOW_S + 222));
    assert_eq!(
        get(&env, "/v1/health").1,
        json!({"ok":true,"linked":true,"access_exp":NOW_S + 111,"refresh_exp":NOW_S + 222})
    );
}

// ---- errors ----

#[test]
fn auth_required_on_v1() {
    let (env, _) = linked();
    let send = |key: Option<&str>| {
        block_on(env.relay.handle(req(Method::Get, "/v1/health", key, ""))).status
    };
    assert_eq!(send(None), 401);
    assert_eq!(send(Some("wrong")), 401);
    assert_eq!(send(Some("")), 401);
    assert_eq!(send(Some("devkey")), 200);
    let r = block_on(
        env.relay
            .handle(req(Method::Get, "/v1/health", Some("nope"), "")),
    );
    assert_eq!(
        serde_json::from_slice::<Value>(&r.body).unwrap(),
        json!({"ok":false,"err":"bad_key"})
    );
}

#[test]
fn empty_configured_key_never_matches() {
    let mut c = cfg();
    c.device_key = String::new();
    let env = env_with(FakeHue::new(), c);
    let r = block_on(
        env.relay
            .handle(req(Method::Get, "/v1/health", Some(""), "")),
    );
    assert_eq!(r.status, 401);
}

#[test]
fn not_found_cases() {
    let (env, _) = linked();
    assert_eq!(get(&env, "/v1/nope"), err(404, "not_found"));
    assert_eq!(get(&env, "/elsewhere"), err(404, "not_found"));
    assert_eq!(get(&env, "/v1/rooms/missing"), err(404, "not_found"));
    assert_eq!(
        post(&env, "/v1/rooms/missing/state", r#"{"b":5}"#),
        err(404, "not_found")
    );
    assert_eq!(get(&env, "/v1/rooms/missing/scenes"), err(404, "not_found"));
    assert_eq!(
        post(&env, "/v1/scenes/nope/recall", ""),
        err(404, "not_found")
    );
    assert_eq!(
        post(&env, "/v1/scenes/a%2Fb/recall", ""),
        err(404, "not_found")
    );
}

#[test]
fn state_validation() {
    let (env, hue) = linked();
    for body in [
        "",
        "not json",
        "{}",
        r#"{"tms":100}"#,
        r#"{"b":101}"#,
        r#"{"b":"x"}"#,
        r#"{"ct":152}"#,
        r#"{"ct":501}"#,
        r#"{"on":true,"tms":2001}"#,
        r#"{"on":true,"tms":-1}"#,
    ] {
        assert_eq!(
            post(&env, "/v1/rooms/room-living/state", body),
            err(400, "bad_request"),
            "{body}"
        );
    }
    assert!(hue.commands().is_empty());
    // Boundaries are accepted.
    for (i, body) in [
        r#"{"ct":153}"#,
        r#"{"ct":500}"#,
        r#"{"b":100,"tms":2000}"#,
        r#"{"b":-5}"#,
        r#"{"on":false,"tms":0}"#,
    ]
    .iter()
    .enumerate()
    {
        env.clock.advance_ms(1000 * (i as u64 + 1));
        assert_eq!(
            post(&env, "/v1/rooms/room-living/state", body).0,
            200,
            "{body}"
        );
    }
}

#[test]
fn rate_limit_per_room() {
    let (env, hue) = linked();
    let p = |room: &str| post(&env, &format!("/v1/rooms/{room}/state"), r#"{"b":50}"#);
    assert_eq!(p("room-living").0, 200);
    assert_eq!(p("room-living"), err(429, "slow_down"));
    assert_eq!(p("room-office").0, 200, "other rooms are independent");
    env.clock.advance_ms(299);
    assert_eq!(p("room-living").0, 429);
    env.clock.advance_ms(1);
    assert_eq!(p("room-living").0, 200);
    assert_eq!(hue.commands().len(), 3);
}

#[test]
fn hue_failures_map_to_502_and_504() {
    let (env, http) = scripted();
    cache_rooms(&env, &[("r1", "Room")]);
    http.push_json(500, "oops");
    assert_eq!(get(&env, "/v1/rooms/r1"), err(502, "hue_error"));
    // 200 with a non-empty errors array is still a failure.
    http.push_json(
        200,
        r#"{"errors":[{"description":"bridge offline"}],"data":[]}"#,
    );
    assert_eq!(get(&env, "/v1/rooms/r1"), err(502, "hue_error"));
    http.push_json(200, "<html>");
    assert_eq!(get(&env, "/v1/rooms/r1"), err(502, "hue_error"));
    http.push(Err(HttpError::Transport("dns".into())));
    assert_eq!(get(&env, "/v1/rooms/r1"), err(502, "hue_error"));
    http.push(Err(HttpError::Timeout));
    assert_eq!(get(&env, "/v1/rooms/r1"), err(504, "hue_timeout"));
    http.push_json(404, "{}");
    assert_eq!(
        post(&env, "/v1/scenes/abc/recall", ""),
        err(404, "not_found")
    );
}

#[test]
fn not_linked_is_reauth() {
    let env = env_with(FakeHue::new(), cfg());
    assert_eq!(get(&env, "/v1/rooms"), err(503, "reauth"));
    // Tokens but no app key.
    seed_tokens(&env.kv, FAKE_ACCESS, Some(NOW_S + 86_400), None);
    env.kv.map_remove(KEY_APPKEY);
    assert_eq!(get(&env, "/v1/rooms"), err(503, "reauth"));
}

// ---- token handling ----

#[test]
fn refreshes_before_expiry_and_rotates() {
    let hue = FakeHue::new();
    let env = env_with(hue.clone(), cfg());
    seed_tokens(&env.kv, "stale", Some(NOW_S + 299), Some(NOW_S + 900_000));
    assert_eq!(get(&env, "/v1/rooms").0, 200);
    let calls = hue.calls();
    assert_eq!(calls[0], "Post /v2/oauth2/token");
    assert_eq!(calls.iter().filter(|c| c.contains("oauth2")).count(), 1);
    let t: Tokens = serde_json::from_str(&env.kv.value(KEY_TOKENS).unwrap()).unwrap();
    assert_eq!(t.access, FAKE_ACCESS);
    assert_eq!(t.refresh, FAKE_REFRESH);
    assert_eq!(t.access_exp, Some(NOW_S + 604_800));
    assert_eq!(t.refresh_exp, Some(NOW_S + 8_640_000));
}

#[test]
fn no_refresh_when_token_is_fresh() {
    let (env, hue) = linked();
    get(&env, "/v1/rooms");
    assert!(!hue.calls().iter().any(|c| c.contains("oauth2")));
}

#[test]
fn token_request_uses_basic_auth_and_form_body() {
    let (env, http) = scripted();
    seed_tokens(&env.kv, "acc", Some(NOW_S + 10), None);
    http.push_json(200, r#"{"access_token":"n","expires_in":3600}"#);
    http.push_json(200, &clip(json!([])));
    get(&env, "/v1/rooms/x");
    let r = &http.requests()[0];
    assert_eq!(r.url, "https://api.meethue.com/v2/oauth2/token");
    let auth = &r
        .headers
        .iter()
        .find(|(k, _)| k == "authorization")
        .unwrap()
        .1;
    assert_eq!(auth, "Basic Y2lkOmNzZWNyZXQ="); // cid:csecret
    assert_eq!(
        String::from_utf8_lossy(&r.body),
        "grant_type=refresh_token&refresh_token=old-refresh"
    );
}

#[test]
fn on_401_refresh_once_and_retry_once() {
    let hue = FakeHue::new();
    let env = env_with(hue.clone(), cfg());
    // Not near expiry as far as we know, but Hue rejects the access token.
    seed_tokens(
        &env.kv,
        "revoked",
        Some(NOW_S + 86_400),
        Some(NOW_S + 900_000),
    );
    assert_eq!(get(&env, "/v1/rooms").0, 200);
    let calls = hue.calls();
    assert_eq!(calls[0], "Get /route/clip/v2/resource/room");
    assert_eq!(calls[1], "Post /v2/oauth2/token");
    assert_eq!(calls[2], "Get /route/clip/v2/resource/room");
}

#[test]
fn refresh_failure_is_reauth() {
    let (env, http) = scripted();
    http.push_json(401, "{}");
    http.push_json(400, r#"{"error":"invalid_grant"}"#);
    assert_eq!(get(&env, "/v1/rooms/x"), err(503, "reauth"));
    assert_eq!(http.requests().len(), 2, "no further retries");

    // Proactive refresh failing is the same.
    seed_tokens(&env.kv, "acc", Some(NOW_S + 10), Some(NOW_S + 900_000));
    http.push_json(401, "{}");
    assert_eq!(get(&env, "/v1/rooms/x"), err(503, "reauth"));
}

#[test]
fn second_401_after_refresh_is_reauth() {
    let (env, http) = scripted();
    http.push_json(401, "{}");
    http.push_json(200, r#"{"access_token":"n","expires_in":3600}"#);
    http.push_json(401, "{}");
    assert_eq!(get(&env, "/v1/rooms/x"), err(503, "reauth"));
    assert_eq!(http.requests().len(), 3);
}

#[test]
fn expired_refresh_token_is_reauth_without_calling_hue() {
    let (env, http) = scripted();
    seed_tokens(&env.kv, "acc", Some(NOW_S + 10), Some(NOW_S - 1));
    assert_eq!(get(&env, "/v1/rooms/x"), err(503, "reauth"));
    assert!(http.requests().is_empty());
}

#[test]
fn token_response_parsing_is_tolerant() {
    let p = |v: Value, prev: Option<&Tokens>| Tokens::from_response(&v, 1000, prev);
    let t = p(json!({"access_token":"a","refresh_token":"r","access_token_expires_in":"604800","refresh_token_expires_in":86400}), None).unwrap();
    assert_eq!((t.access_exp, t.refresh_exp), (Some(605_800), Some(87_400)));
    let t = p(
        json!({"access_token":"a","refresh_token":"r","expires_in":60}),
        None,
    )
    .unwrap();
    assert_eq!((t.access_exp, t.refresh_exp), (Some(1060), None));
    let prev = Tokens {
        access: "o".into(),
        refresh: "keep".into(),
        access_exp: None,
        refresh_exp: Some(5),
    };
    let t = p(json!({"access_token":"a"}), Some(&prev)).unwrap();
    assert_eq!(
        (t.refresh.as_str(), t.access_exp, t.refresh_exp),
        ("keep", None, Some(5))
    );
    assert!(p(json!({"refresh_token":"r"}), None).is_err());
    assert!(p(json!({"access_token":"a"}), None).is_err());
}

#[test]
fn cron_refreshes_only_when_expiring_within_48h() {
    let (env, hue) = linked(); // access good for 24 h
    block_on(env.relay.scheduled()).unwrap();
    assert_eq!(
        hue.calls().iter().filter(|c| c.contains("oauth2")).count(),
        1
    );

    hue.clear_calls();
    // Fresh tokens now last 7 days: nothing to do.
    block_on(env.relay.scheduled()).unwrap();
    assert!(hue.calls().is_empty());

    // Unlinked: nothing to do.
    let empty = env_with(FakeHue::new(), cfg());
    block_on(empty.relay.scheduled()).unwrap();
}

#[test]
fn cron_failure_is_reported() {
    let (env, http) = scripted();
    seed_tokens(&env.kv, "acc", Some(NOW_S + 3600), None);
    http.push_json(400, "{}");
    assert!(matches!(
        block_on(env.relay.scheduled()),
        Err(Error::Reauth)
    ));
}

// ---- setup / oauth ----

fn browser(env: &Env<FakeHue>, target: &str) -> Response {
    block_on(env.relay.handle(req(Method::Get, target, None, "")))
}

#[test]
fn setup_checks_key_and_redirects_with_state() {
    let env = env_with(FakeHue::new(), cfg());
    assert_eq!(browser(&env, "/setup").status, 401);
    assert_eq!(browser(&env, "/setup?key=wrong").status, 401);
    let r = browser(&env, "/setup?key=setupkey");
    assert_eq!(r.status, 302);
    let loc = &r.headers.iter().find(|(k, _)| k == "location").unwrap().1;
    let state = "00000000000000000000000000000001";
    assert_eq!(
        loc,
        &format!(
            "https://api.meethue.com/v2/oauth2/authorize?client_id=cid&response_type=code&state={state}"
        )
    );
    assert_eq!(
        env.kv.ttl_of(&format!("oauth:state:{state}")),
        Some(Some(600))
    );
}

#[test]
fn oauth_callback_links_and_state_is_single_use() {
    let hue = FakeHue::new();
    let env = env_with(hue.clone(), cfg());
    browser(&env, "/setup?key=setupkey");
    let state = "00000000000000000000000000000001";

    assert_eq!(
        browser(&env, "/oauth/callback?code=c&state=bogus").status,
        400
    );
    assert_eq!(browser(&env, "/oauth/callback?state=x").status, 400);

    let r = browser(&env, &format!("/oauth/callback?code=abc&state={state}"));
    assert_eq!(r.status, 200);
    assert!(String::from_utf8_lossy(&r.body).contains("Linked"));
    assert_eq!(env.kv.value(KEY_APPKEY).as_deref(), Some(FAKE_APP_KEY));
    let t: Tokens = serde_json::from_str(&env.kv.value(KEY_TOKENS).unwrap()).unwrap();
    assert_eq!(t.access, FAKE_ACCESS);
    assert_eq!(
        hue.calls(),
        [
            "Post /v2/oauth2/token",
            "Put /route/api/0/config",
            "Post /route/api"
        ]
    );
    assert_eq!(get(&env, "/v1/rooms").0, 200);

    // Replaying the same state fails.
    assert_eq!(
        browser(&env, &format!("/oauth/callback?code=abc&state={state}")).status,
        400
    );
}

#[test]
fn oauth_callback_with_app_key_override_skips_creation() {
    let hue = FakeHue::new();
    let mut c = cfg();
    c.hue_app_key = Some(FAKE_APP_KEY.into());
    let env = env_with(hue.clone(), c);
    browser(&env, "/setup?key=setupkey");
    let state = "00000000000000000000000000000001";
    assert_eq!(
        browser(&env, &format!("/oauth/callback?code=abc&state={state}")).status,
        200
    );
    assert_eq!(hue.calls(), ["Post /v2/oauth2/token"]);
    assert!(!env.kv.contains(KEY_APPKEY));
    assert_eq!(get(&env, "/v1/rooms").0, 200);
}

#[test]
fn oauth_callback_token_failure_is_502() {
    let (env, http) = scripted();
    env.kv.set("oauth:state:s1", "1");
    http.push_json(400, "{}");
    let r = block_on(env.relay.handle(req(
        Method::Get,
        "/oauth/callback?code=c&state=s1",
        None,
        "",
    )));
    assert_eq!(r.status, 502);
}

// ---- size ----

#[test]
fn payload_sizes() {
    let (env, _) = linked();
    let r = block_on(
        env.relay
            .handle(req(Method::Get, "/v1/rooms", Some("devkey"), "")),
    );
    assert!(r.body.len() < 1024, "3 rooms: {} bytes", r.body.len());

    let (env, http) = scripted();
    let ids: Vec<String> = (0..30)
        .map(|i| format!("{i:08x}-0000-4000-8000-000000000000"))
        .collect();
    let rooms: Vec<(&str, String)> = ids.iter().map(|i| (i.as_str(), "N".repeat(24))).collect();
    let pairs: Vec<(&str, &str)> = rooms.iter().map(|(i, n)| (*i, n.as_str())).collect();
    cache_rooms(&env, &pairs);
    let groups: Vec<Value> = ids.iter().map(|i| json!({"id": format!("g-{i}"), "on": {"on": true}, "dimming": {"brightness": 55.5}})).collect();
    http.push_json(200, &clip(Value::Array(groups)));
    let r = block_on(
        env.relay
            .handle(req(Method::Get, "/v1/rooms", Some("devkey"), "")),
    );
    assert_eq!(r.status, 200);
    assert!(r.body.len() < 4096, "30 rooms: {} bytes", r.body.len());
}

// ---- review fixes ----

fn tokens_in(kv: &MemKv) -> Tokens {
    serde_json::from_str(&kv.value(KEY_TOKENS).unwrap()).unwrap()
}

/// Wraps `ScriptedHttp`; when the token endpoint is called, another "request"
/// has just stored rotated tokens in KV.
struct RotateOnRefresh {
    inner: ScriptedHttp,
    kv: MemKv,
}

impl Http for RotateOnRefresh {
    async fn send(&self, r: HttpRequest) -> Result<HttpResponse, HttpError> {
        if r.url.contains("oauth2/token") {
            let t = Tokens {
                access: "rotated".into(),
                refresh: "new-refresh".into(),
                access_exp: Some(NOW_S + 86_400),
                refresh_exp: None,
            };
            self.kv.set(KEY_TOKENS, &serde_json::to_string(&t).unwrap());
        }
        self.inner.send(r).await
    }
}

#[test]
fn refresh_race_uses_rotated_tokens_from_kv() {
    let script = ScriptedHttp::default();
    let kv = MemKv::default();
    let clock = ManualClock::new(NOW_MS);
    let relay = Relay::new(
        cfg(),
        RotateOnRefresh {
            inner: script.clone(),
            kv: kv.clone(),
        },
        kv.clone(),
        clock.clone(),
        SeqRng::default(),
    );
    let env = Env {
        relay,
        kv: kv.clone(),
        clock,
    };
    seed_tokens(&kv, "acc", Some(NOW_S + 86_400), Some(NOW_S + 900_000));
    cache_rooms_kv(&kv, "r1");
    script.push_json(401, "{}");
    script.push_json(400, r#"{"error":"invalid_grant"}"#); // our refresh token was already used
    script.push_json(200, &clip(json!([{"id":"g","on":{"on":true}}])));
    assert_eq!(get(&env, "/v1/rooms/r1").0, 200);
    let reqs = script.requests();
    assert_eq!(reqs.len(), 3);
    assert!(
        reqs[2]
            .headers
            .iter()
            .any(|(k, v)| k == "authorization" && v == "Bearer rotated")
    );
    assert_eq!(tokens_in(&kv).refresh, "new-refresh");
}

fn cache_rooms_kv(kv: &MemKv, id: &str) {
    kv.set(
        "cache:rooms",
        &json!([{"id": id, "n": "Room", "g": "g", "ct": true}]).to_string(),
    );
}

#[test]
fn only_400_and_401_from_token_endpoint_mean_reauth() {
    for (status, want) in [
        (400, err(503, "reauth")),
        (401, err(503, "reauth")),
        (429, err(502, "hue_error")),
        (408, err(502, "hue_error")),
    ] {
        let (env, http) = scripted();
        http.push_json(401, "{}");
        http.push_json(status, "{}");
        assert_eq!(get(&env, "/v1/rooms/x"), want, "{status}");
    }
}

#[test]
fn transient_refresh_failure_uses_unexpired_access_token() {
    let (env, http) = scripted();
    seed_tokens(&env.kv, "acc", Some(NOW_S + 100), Some(NOW_S + 900_000)); // inside window, not expired
    http.push(Err(HttpError::Timeout));
    http.push_json(200, &clip(json!([{"id":"g","on":{"on":true}}])));
    cache_rooms(&env, &[("r1", "Room")]);
    assert_eq!(get(&env, "/v1/rooms/r1").0, 200);
    let reqs = http.requests();
    assert!(
        reqs[1]
            .headers
            .iter()
            .any(|(k, v)| k == "authorization" && v == "Bearer acc")
    );

    // 5xx too.
    let (env, http) = scripted();
    seed_tokens(&env.kv, "acc", Some(NOW_S + 100), None);
    http.push_json(503, "{}");
    http.push_json(200, &clip(json!([{"id":"g","on":{"on":true}}])));
    cache_rooms(&env, &[("r1", "Room")]);
    assert_eq!(get(&env, "/v1/rooms/r1").0, 200);

    // But an already expired access token surfaces the failure.
    let (env, http) = scripted();
    seed_tokens(&env.kv, "acc", Some(NOW_S - 1), None);
    http.push(Err(HttpError::Timeout));
    cache_rooms(&env, &[("r1", "Room")]);
    assert_eq!(get(&env, "/v1/rooms/r1"), err(504, "hue_timeout"));
}

#[test]
fn expiry_arithmetic_saturates() {
    let t = Tokens::from_response(
        &json!({"access_token":"a","refresh_token":"r","expires_in":u64::MAX,"refresh_token_expires_in":u64::MAX}),
        1000,
        None,
    )
    .unwrap();
    assert_eq!(
        (t.access_exp, t.refresh_exp),
        (Some(u64::MAX), Some(u64::MAX))
    );
}

#[test]
fn transport_check() {
    assert!(transport_allowed("https", "x.workers.dev"));
    assert!(transport_allowed("http", "localhost"));
    assert!(transport_allowed("http", "127.0.0.1"));
    assert!(!transport_allowed("http", "x.workers.dev"));
}

#[test]
fn health_not_linked_when_refresh_token_expired() {
    let env = env_with(FakeHue::new(), cfg());
    seed_tokens(&env.kv, "a", None, Some(NOW_S - 5));
    assert_eq!(
        get(&env, "/v1/health").1,
        json!({"ok":true,"linked":false,"access_exp":0,"refresh_exp":NOW_S - 5})
    );
}

#[test]
fn rooms_list_capped_and_under_4kb() {
    let (env, http) = scripted();
    env.kv.map_remove("cache:rooms");
    let rooms: Vec<Value> = (0..40)
        .map(|i| json!({"id": format!("{i:08x}-0000-4000-8000-000000000000"), "metadata": {"name": format!("{}{i:02}", "R".repeat(22))}, "children": [], "services": [{"rid": format!("g{i}"), "rtype": "grouped_light"}]}))
        .collect();
    http.push_json(200, &clip(Value::Array(rooms)));
    http.push_json(200, &clip(json!([])));
    http.push_json(200, &clip(json!([])));
    let r = block_on(
        env.relay
            .handle(req(Method::Get, "/v1/rooms", Some("devkey"), "")),
    );
    let v: Value = serde_json::from_slice(&r.body).unwrap();
    assert_eq!(v["rooms"].as_array().unwrap().len(), 30);
    assert_eq!(v["rooms"][0]["n"], format!("{}00", "R".repeat(22)));
    assert!(r.body.len() < 4096, "{} bytes", r.body.len());
}

#[test]
fn hue_404_invalidates_caches() {
    let (env, hue) = linked();
    get(&env, "/v1/rooms/room-living/scenes");
    assert!(env.kv.contains("cache:rooms"));
    assert!(env.kv.contains("cache:scenes:room-living"));
    // Cache goes stale: group no longer exists in Hue.
    env.kv.set(
        "cache:rooms",
        r#"[{"id":"room-living","n":"Living room","g":"gone","ct":true}]"#,
    );
    assert_eq!(get(&env, "/v1/rooms/room-living"), err(404, "not_found"));
    assert!(!env.kv.contains("cache:rooms"));
    assert!(!env.kv.contains("cache:scenes:room-living"));
    // The next refresh repopulates.
    assert_eq!(get(&env, "/v1/rooms").0, 200);
    assert!(env.kv.contains("cache:rooms"));
    let _ = hue;

    // Same for a state POST and a scene recall.
    env.kv.set(
        "cache:rooms",
        r#"[{"id":"room-living","n":"L","g":"gone","ct":true}]"#,
    );
    assert_eq!(
        post(&env, "/v1/rooms/room-living/state", r#"{"b":5}"#),
        err(404, "not_found")
    );
    assert!(!env.kv.contains("cache:rooms"));
    assert_eq!(get(&env, "/v1/rooms").0, 200);
    assert_eq!(
        post(&env, "/v1/scenes/nope/recall", ""),
        err(404, "not_found")
    );
}

#[test]
fn relink_clears_caches() {
    let hue = FakeHue::new();
    let env = env_with(hue, cfg());
    env.kv.set("cache:rooms", "[]");
    browser(&env, "/setup?key=setupkey");
    let state = "00000000000000000000000000000001";
    assert_eq!(
        browser(&env, &format!("/oauth/callback?code=abc&state={state}")).status,
        200
    );
    assert!(!env.kv.contains("cache:rooms"));
}

#[test]
fn every_v1_route_requires_key() {
    let (env, hue) = linked();
    for (m, p) in [
        (Method::Get, "/v1/health"),
        (Method::Get, "/v1/rooms"),
        (Method::Get, "/v1/rooms/room-living"),
        (Method::Post, "/v1/rooms/room-living/state"),
        (Method::Get, "/v1/rooms/room-living/scenes"),
        (Method::Post, "/v1/scenes/s1/recall"),
        (Method::Get, "/v1/unknown"),
    ] {
        let r = block_on(env.relay.handle(req(m, p, None, r#"{"b":1}"#)));
        assert_eq!(r.status, 401, "{p}");
    }
    assert!(hue.calls().is_empty());
}
