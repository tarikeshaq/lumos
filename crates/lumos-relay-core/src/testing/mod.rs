//! Test doubles: in-memory KV, manual clock, deterministic RNG, a scripted
//! `Http` and a stateful fake Hue. Used by unit tests and the dev relay.

mod fake_hue;

use std::cell::{Cell, RefCell};
use std::collections::{HashMap, VecDeque};
use std::rc::Rc;

pub use fake_hue::{FAKE_ACCESS, FAKE_APP_KEY, FAKE_REFRESH, FakeHue};

use crate::traits::{
    Clock, Http, HttpError, HttpRequest, HttpResponse, Kv, KvError, Rng, RngError,
};

type Entries = HashMap<String, (String, Option<u64>)>;

/// In-memory KV. Clones share state. TTLs are recorded, not enforced.
#[derive(Clone, Default)]
pub struct MemKv {
    map: Rc<RefCell<Entries>>,
}

impl MemKv {
    pub fn ttl_of(&self, key: &str) -> Option<Option<u64>> {
        self.map.borrow().get(key).map(|(_, t)| *t)
    }

    pub fn contains(&self, key: &str) -> bool {
        self.map.borrow().contains_key(key)
    }

    pub fn value(&self, key: &str) -> Option<String> {
        self.map.borrow().get(key).map(|(v, _)| v.clone())
    }

    pub fn set(&self, key: &str, value: &str) {
        self.map
            .borrow_mut()
            .insert(key.to_string(), (value.to_string(), None));
    }
}

impl Kv for MemKv {
    async fn get(&self, key: &str) -> Result<Option<String>, KvError> {
        Ok(self.value(key))
    }

    async fn put(&self, key: &str, value: &str, ttl_secs: Option<u64>) -> Result<(), KvError> {
        self.map
            .borrow_mut()
            .insert(key.to_string(), (value.to_string(), ttl_secs));
        Ok(())
    }

    async fn delete(&self, key: &str) -> Result<(), KvError> {
        self.map.borrow_mut().remove(key);
        Ok(())
    }
}

/// A clock that only moves when told to. Clones share time.
#[derive(Clone, Default)]
pub struct ManualClock {
    now: Rc<Cell<u64>>,
}

impl ManualClock {
    pub fn new(now_ms: u64) -> Self {
        Self {
            now: Rc::new(Cell::new(now_ms)),
        }
    }

    pub fn advance_ms(&self, ms: u64) {
        self.now.set(self.now.get() + ms);
    }
}

impl Clock for ManualClock {
    fn now_ms(&self) -> u64 {
        self.now.get()
    }
}

/// Counter-based "randomness": `00..01`, `00..02`, ...
#[derive(Clone, Default)]
pub struct SeqRng {
    n: Rc<Cell<u64>>,
}

impl Rng for SeqRng {
    fn hex(&self, n_bytes: usize) -> Result<String, RngError> {
        self.n.set(self.n.get() + 1);
        Ok(format!("{:0>width$x}", self.n.get(), width = n_bytes * 2))
    }
}

/// `Http` that replays queued responses in order and records requests.
#[derive(Clone, Default)]
pub struct ScriptedHttp {
    queue: Rc<RefCell<VecDeque<Result<HttpResponse, HttpError>>>>,
    seen: Rc<RefCell<Vec<HttpRequest>>>,
}

impl ScriptedHttp {
    pub fn push(&self, r: Result<HttpResponse, HttpError>) {
        self.queue.borrow_mut().push_back(r);
    }

    pub fn push_json(&self, status: u16, body: &str) {
        self.push(Ok(HttpResponse {
            status,
            headers: Vec::new(),
            body: body.as_bytes().to_vec(),
        }));
    }

    pub fn requests(&self) -> Vec<HttpRequest> {
        self.seen.borrow().clone()
    }
}

impl Http for ScriptedHttp {
    async fn send(&self, req: HttpRequest) -> Result<HttpResponse, HttpError> {
        self.seen.borrow_mut().push(req);
        self.queue
            .borrow_mut()
            .pop_front()
            .unwrap_or_else(|| Err(HttpError::Transport("script exhausted".into())))
    }
}

impl MemKv {
    /// Remove a key without going through the async trait.
    pub fn map_remove(&self, key: &str) {
        self.map.borrow_mut().remove(key);
    }
}
