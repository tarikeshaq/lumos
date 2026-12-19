//! A stateful in-process fake of the Hue cloud (OAuth + CLIP v2 subset).

use std::cell::RefCell;
use std::rc::Rc;

use serde_json::{Value, json};

use crate::traits::{Http, HttpError, HttpRequest, HttpResponse, Method};

pub const FAKE_ACCESS: &str = "fake-access";
pub const FAKE_REFRESH: &str = "fake-refresh";
pub const FAKE_APP_KEY: &str = "fake-app-key";

struct Scene {
    id: String,
    name: &'static str,
    bright: f64,
}

struct Room {
    slug: &'static str,
    name: &'static str,
    on: bool,
    bright: f64,
    ct: bool,
    scenes: Vec<Scene>,
}

impl Room {
    fn new(
        slug: &'static str,
        name: &'static str,
        on: bool,
        bright: f64,
        ct: bool,
        scenes: &[(&'static str, f64)],
    ) -> Self {
        Self {
            slug,
            name,
            on,
            bright,
            ct,
            scenes: scenes
                .iter()
                .map(|(n, b)| Scene {
                    id: format!("scene-{slug}-{}", n.to_lowercase().replace(' ', "-")),
                    name: n,
                    bright: *b,
                })
                .collect(),
        }
    }

    fn room_id(&self) -> String {
        format!("room-{}", self.slug)
    }

    fn group_id(&self) -> String {
        format!("gl-{}", self.slug)
    }

    fn group_json(&self) -> Value {
        json!({"id": self.group_id(), "on": {"on": self.on}, "dimming": {"brightness": self.bright}})
    }
}

type Logger = Rc<dyn Fn(&str)>;

struct Inner {
    rooms: Vec<Room>,
    calls: Vec<String>,
    commands: Vec<String>,
    logger: Option<Logger>,
}

/// Fake Hue with three rooms. Clones share state.
#[derive(Clone)]
pub struct FakeHue {
    inner: Rc<RefCell<Inner>>,
}

impl Default for FakeHue {
    fn default() -> Self {
        Self::new()
    }
}

fn reply(status: u16, body: Value) -> Result<HttpResponse, HttpError> {
    Ok(HttpResponse {
        status,
        headers: vec![("content-type".into(), "application/json".into())],
        body: body.to_string().into_bytes(),
    })
}

fn data(items: Vec<Value>) -> Result<HttpResponse, HttpError> {
    reply(200, json!({"errors": [], "data": items}))
}

fn header<'a>(req: &'a HttpRequest, name: &str) -> Option<&'a str> {
    req.headers
        .iter()
        .find(|(k, _)| k.eq_ignore_ascii_case(name))
        .map(|(_, v)| v.as_str())
}

impl FakeHue {
    pub fn new() -> Self {
        let rooms = vec![
            Room::new(
                "living",
                "Living room",
                true,
                62.0,
                true,
                &[
                    ("Relax", 40.0),
                    ("Concentrate", 100.0),
                    ("Energize", 90.0),
                    ("Nightlight", 5.0),
                ],
            ),
            Room::new(
                "office",
                "Office",
                false,
                40.0,
                false,
                &[("Read", 70.0), ("Focus", 100.0)],
            ),
            Room::new(
                "bedroom",
                "Bedroom",
                true,
                20.0,
                true,
                &[("Sleep", 10.0), ("Wake up", 60.0), ("Reading", 50.0)],
            ),
        ];
        Self {
            inner: Rc::new(RefCell::new(Inner {
                rooms,
                calls: Vec::new(),
                commands: Vec::new(),
                logger: None,
            })),
        }
    }

    /// Called with a line for every state-changing command.
    pub fn set_logger(&self, f: impl Fn(&str) + 'static) {
        self.inner.borrow_mut().logger = Some(Rc::new(f));
    }

    /// `"METHOD path"` of every request received so far.
    pub fn calls(&self) -> Vec<String> {
        self.inner.borrow().calls.clone()
    }

    pub fn clear_calls(&self) {
        self.inner.borrow_mut().calls.clear();
    }

    pub fn commands(&self) -> Vec<String> {
        self.inner.borrow().commands.clone()
    }

    /// `(on, brightness)` of a room by its id, e.g. `room-living`.
    pub fn room_state(&self, room_id: &str) -> Option<(bool, f64)> {
        self.inner
            .borrow()
            .rooms
            .iter()
            .find(|r| r.room_id() == room_id)
            .map(|r| (r.on, r.bright))
    }

    fn command(inner: &mut Inner, line: String) {
        if let Some(l) = &inner.logger {
            l(&line);
        }
        inner.commands.push(line);
    }

    fn handle(&self, req: &HttpRequest) -> Result<HttpResponse, HttpError> {
        let mut inner = self.inner.borrow_mut();
        let path = req
            .url
            .split_once("://")
            .and_then(|(_, rest)| rest.find('/').map(|i| &rest[i..]))
            .unwrap_or("/");
        inner.calls.push(format!("{:?} {path}", req.method));
        let body: Value = serde_json::from_slice(&req.body).unwrap_or(Value::Null);

        if path == "/v2/oauth2/token" && req.method == Method::Post {
            return reply(
                200,
                json!({
                    "access_token": FAKE_ACCESS,
                    "refresh_token": FAKE_REFRESH,
                    "access_token_expires_in": "604800",
                    "refresh_token_expires_in": "8640000",
                    "token_type": "bearer",
                }),
            );
        }
        if header(req, "authorization") != Some(&format!("Bearer {FAKE_ACCESS}")) {
            return reply(401, json!({"fault": "invalid token"}));
        }
        match (req.method, path) {
            (Method::Put, "/route/api/0/config") => {
                return reply(200, json!([{"success": {"/config/linkbutton": true}}]));
            }
            (Method::Post, "/route/api") => {
                return reply(200, json!([{"success": {"username": FAKE_APP_KEY}}]));
            }
            _ => {}
        }
        let Some(res) = path.strip_prefix("/route/clip/v2/resource/") else {
            return reply(
                404,
                json!({"errors": [{"description": "not found"}], "data": []}),
            );
        };
        if header(req, "hue-application-key") != Some(FAKE_APP_KEY) {
            return reply(
                403,
                json!({"errors": [{"description": "bad application key"}]}),
            );
        }
        let (kind, id) = match res.split_once('/') {
            Some((k, i)) => (k, Some(i)),
            None => (res, None),
        };
        let missing = || {
            reply(
                404,
                json!({"errors": [{"description": "not found"}], "data": []}),
            )
        };
        match (req.method, kind, id) {
            (Method::Get, "room", None) => data(
                inner
                    .rooms
                    .iter()
                    .map(|r| {
                        json!({
                            "id": r.room_id(),
                            "metadata": {"name": r.name},
                            "children": [{"rid": format!("dev-{}", r.slug), "rtype": "device"}],
                            "services": [{"rid": r.group_id(), "rtype": "grouped_light"}],
                        })
                    })
                    .collect(),
            ),
            (Method::Get, "light", None) => data(
                inner
                    .rooms
                    .iter()
                    .map(|r| {
                        let mut l = json!({
                            "id": format!("light-{}", r.slug),
                            "owner": {"rid": format!("dev-{}", r.slug), "rtype": "device"},
                        });
                        if r.ct {
                            l["color_temperature"] = json!({"mirek": 300});
                        }
                        l
                    })
                    .collect(),
            ),
            (Method::Get, "grouped_light", None) => {
                data(inner.rooms.iter().map(Room::group_json).collect())
            }
            (Method::Get, "grouped_light", Some(id)) => {
                match inner.rooms.iter().find(|r| r.group_id() == id) {
                    Some(r) => data(vec![r.group_json()]),
                    None => missing(),
                }
            }
            (Method::Get, "scene", None) => data(
                inner
                    .rooms
                    .iter()
                    .flat_map(|r| {
                        r.scenes.iter().map(|s| {
                            json!({
                                "id": s.id,
                                "metadata": {"name": s.name},
                                "group": {"rid": r.room_id(), "rtype": "room"},
                            })
                        })
                    })
                    .collect::<Vec<_>>(),
            ),
            (Method::Put, "grouped_light", Some(id)) => {
                let Some(room) = inner.rooms.iter_mut().find(|r| r.group_id() == id) else {
                    return missing();
                };
                if let Some(v) = body.pointer("/on/on").and_then(Value::as_bool) {
                    room.on = v;
                }
                if let Some(v) = body.pointer("/dimming/brightness").and_then(Value::as_f64) {
                    room.bright = v;
                }
                let line = format!(
                    "{}: on={} b={} body={}",
                    room.name, room.on, room.bright, body
                );
                let rid = room.group_id();
                Self::command(&mut inner, line);
                data(vec![json!({"rid": rid, "rtype": "grouped_light"})])
            }
            (Method::Put, "scene", Some(id)) => {
                let mut found = None;
                for room in inner.rooms.iter_mut() {
                    if let Some(s) = room.scenes.iter().find(|s| s.id == id) {
                        room.on = true;
                        room.bright = s.bright;
                        found = Some(format!("{}: scene {} -> b={}", room.name, s.name, s.bright));
                    }
                }
                match found {
                    Some(line) => {
                        Self::command(&mut inner, line);
                        data(vec![json!({"rid": id, "rtype": "scene"})])
                    }
                    None => missing(),
                }
            }
            _ => missing(),
        }
    }
}

impl Http for FakeHue {
    async fn send(&self, req: HttpRequest) -> Result<HttpResponse, HttpError> {
        self.handle(&req)
    }
}
