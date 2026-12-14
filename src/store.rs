//! The Rust board owns one atomic snapshot. Legacy stores are import sources only.
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::{
    collections::{HashMap, HashSet},
    fs,
    io::Write,
    path::{Path, PathBuf},
};
use uuid::Uuid;

#[derive(Clone, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct Repo {
    pub name: String,
    pub path: String,
    pub kind: String,
    pub alias: String,
    pub fetched: i64,
}
impl Repo {
    pub fn label(&self) -> &str {
        if self.alias.is_empty() {
            &self.name
        } else {
            &self.alias
        }
    }
}
#[derive(Clone, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct Group {
    pub name: String,
    pub items: Vec<String>,
}
#[derive(Clone, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct Board {
    pub root: Vec<String>,
    pub groups: HashMap<String, Group>,
    pub repos: HashMap<String, Repo>,
    pub closed: HashSet<String>,
    pub expanded: HashSet<String>,
    pub theme: String,
    pub client: String,
    pub terminal: String,
    pub custom: String,
    pub auto: bool,
}
pub fn support() -> PathBuf {
    PathBuf::from(std::env::var_os("HOME").expect("HOME")).join("Library/Application Support")
}
pub fn basename(path: &str) -> String {
    path.rsplit('/').next().unwrap_or(path).to_string()
}
fn string(v: &Value) -> String {
    v.as_str().unwrap_or_default().into()
}
fn read(path: &Path) -> Result<Value, String> {
    match fs::read(path) {
        Ok(bytes) => {
            serde_json::from_slice(&bytes).map_err(|_| format!("配置格式错误 {}", path.display()))
        }
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(Value::Null),
        Err(e) => Err(e.to_string()),
    }
}
impl Board {
    pub fn ordered(&self) -> Vec<String> {
        self.root
            .iter()
            .flat_map(|k| {
                self.groups
                    .get(k)
                    .map(|g| g.items.clone())
                    .unwrap_or_else(|| vec![k.clone()])
            })
            .collect()
    }
    pub fn valid(&self) -> bool {
        let keys = self.ordered();
        let set: HashSet<_> = keys.iter().collect();
        keys.len() == self.repos.len()
            && set.len() == keys.len()
            && keys
                .iter()
                .all(|k| self.repos.contains_key(k) && !self.groups.contains_key(k))
            && self
                .groups
                .keys()
                .all(|g| self.root.iter().filter(|k| *k == g).count() == 1)
    }
    pub fn save(&self, path: &Path) -> Result<(), String> {
        if !self.valid() {
            return Err("布局校验失败，未覆盖原配置".into());
        }
        let write = || -> std::io::Result<()> {
            let dir = path.parent().unwrap();
            fs::create_dir_all(dir)?;
            let mut f = tempfile::NamedTempFile::new_in(dir)?;
            serde_json::to_writer(&mut f, self)?;
            f.flush()?;
            f.as_file().sync_all()?;
            f.persist(path)?;
            Ok(())
        };
        write().map_err(|e| format!("保存失败 {e}"))
    }
    pub fn load(path: &Path, base: &Path) -> Result<Self, String> {
        if path.try_exists().map_err(|e| e.to_string())? {
            let data: Board = serde_json::from_value(read(path)?).map_err(|e| e.to_string())?;
            return data
                .valid()
                .then_some(data)
                .ok_or("布局异常，已保护原配置".into());
        }
        let electron = base.join("GitBoard Electron");
        let mut b = Self::import(
            &read(&base.join("GitBoard/board.json"))?,
            &read(&electron.join("repositories.json"))?,
            &read(&electron.join("remote-preferences.json"))?,
            &storage(&electron)?,
        );
        if b.client.is_empty() {
            b.client = "auto".into()
        }
        if b.terminal.is_empty() || b.terminal == "auto" {
            b.terminal = "terminal".into()
        }
        b.theme = match b.theme.as_str() {
            "浅色" | "light" => "light",
            "深色" | "dark" => "dark",
            _ => "system",
        }
        .into();
        if !b.valid() {
            return Err("导入布局不完整，请检查旧版配置".into());
        }
        Ok(b)
    }
    fn import(old: &Value, added: &Value, prefs: &Value, local: &HashMap<String, String>) -> Self {
        let mut b = Self {
            theme: string(&old["appearance"]),
            terminal: string(&old["preferredTerminal"]),
            custom: string(&old["customTerminalAppPath"]),
            auto: prefs["auto"] == true,
            ..Default::default()
        };
        let mut fetch = old["lastSuccessfulFetchByRepoID"].clone();
        if let Some(a) = fetch.as_array() {
            fetch = Value::Object(
                a.chunks_exact(2)
                    .map(|p| (string(&p[0]), p[1].clone()))
                    .collect(),
            )
        }
        let mut order = vec![];
        for item in old["rootOrder"].as_array().into_iter().flatten() {
            for (field, prefix) in [("repo", "r:"), ("group", "g:")] {
                let v = &item[field]["_0"];
                if let Some(id) = v.as_str().or(v["id"].as_str()) {
                    order.push(format!("{prefix}{id}"))
                }
            }
        }
        let mut seed = vec![];
        for group in old["groups"]
            .as_array()
            .into_iter()
            .flatten()
            .map(Some)
            .chain([None])
        {
            let mut items = vec![];
            let list = group.map(|g| &g["repos"]).unwrap_or(&old["ungroupedRepos"]);
            for r in list.as_array().into_iter().flatten().chain(
                added
                    .as_array()
                    .into_iter()
                    .filter(|_| group.is_none())
                    .flatten(),
            ) {
                let path = string(&r["path"]);
                let id = string(&r["id"]);
                if id.is_empty()
                    || !path.starts_with('/')
                    || b.repos.values().any(|r| r.path == path)
                {
                    continue;
                }
                let name = r["name"]
                    .as_str()
                    .filter(|s| !s.is_empty())
                    .map(str::to_owned)
                    .unwrap_or_else(|| basename(&path));
                let fetched = prefs["lastFetch"][&id]
                    .as_i64()
                    .map(|n| n / 1000)
                    .or_else(|| fetch[&id].as_f64().map(|n| n as i64 + 978307200))
                    .or_else(|| {
                        fetch[&id]
                            .as_str()?
                            .parse::<chrono::DateTime<chrono::FixedOffset>>()
                            .ok()
                            .map(|d| d.timestamp())
                    })
                    .unwrap_or(0);
                let key = format!("r:{id}");
                items.push(key.clone());
                b.repos.insert(
                    key,
                    Repo {
                        kind: string(&r["iconOverride"]),
                        name,
                        path,
                        fetched,
                        ..Default::default()
                    },
                );
            }
            if let Some(g) = group {
                let key = format!("g:{}", string(&g["id"]));
                if g["isExpanded"] == false {
                    b.closed.insert(key.clone());
                }
                b.groups.insert(
                    key.clone(),
                    Group {
                        name: string(&g["name"]),
                        items,
                    },
                );
                seed.push(key);
            } else {
                seed.extend(items)
            }
        }
        seed.sort_by_key(|k| order.iter().position(|i| i == k).unwrap_or(usize::MAX));
        b.root = seed;
        if let Some(theme) = local.get("gitboard-theme") {
            b.theme = theme.clone()
        }
        if let Some(client) = local.get("gitboard-client") {
            b.client = client.clone()
        }
        if let Some(term) = local.get("gitboard-terminal").filter(|v| *v != "inherit") {
            b.terminal = term.clone()
        }
        if let Some(raw) = local
            .get("gitboard-repository-aliases-v1")
            .and_then(|v| serde_json::from_str::<Value>(v).ok())
        {
            for (k, r) in &mut b.repos {
                r.alias = string(&raw[&k[2..]])
            }
        }
        if let Some(layout) = local
            .get("gitboard-electron-layout-v1")
            .and_then(|v| serde_json::from_str::<Value>(v).ok())
        {
            let mut seen = HashSet::new();
            let mut root = vec![];
            let mut groups = HashMap::new();
            for k in layout["root"]
                .as_array()
                .into_iter()
                .flatten()
                .map(string)
                .chain(b.root.clone())
            {
                if !seen.insert(k.clone()) {
                    continue;
                }
                let g = &layout["groups"][&k];
                if k.starts_with("g:") && (g.is_object() || b.groups.contains_key(&k)) {
                    let name = g["name"]
                        .as_str()
                        .map(str::to_owned)
                        .or_else(|| b.groups.get(&k).map(|g| g.name.clone()))
                        .unwrap_or_else(|| "未命名分组".into());
                    let items = g["items"]
                        .as_array()
                        .into_iter()
                        .flatten()
                        .map(string)
                        .filter(|v| b.repos.contains_key(v) && seen.insert(v.clone()))
                        .collect();
                    groups.insert(k.clone(), Group { name, items });
                } else if !b.repos.contains_key(&k) {
                    continue;
                }
                root.push(k)
            }
            for k in &b.root {
                if let Some(g) = b.groups.get(k) {
                    for r in &g.items {
                        if seen.insert(r.clone()) {
                            groups.get_mut(k).unwrap().items.push(r.clone())
                        }
                    }
                }
            }
            b.root = root;
            b.groups = groups;
        }
        b
    }
    pub fn add(&mut self, path: String, name: String, group: Option<&str>) -> Option<String> {
        if !path.starts_with('/') || self.repos.values().any(|r| r.path == path) {
            return None;
        }
        let id = format!("r:{}", Uuid::new_v4());
        let name = if name.is_empty() {
            basename(&path)
        } else {
            name
        };
        self.repos.insert(
            id.clone(),
            Repo {
                name,
                path,
                ..Default::default()
            },
        );
        if let Some(g) = group.and_then(|k| self.groups.get_mut(k)) {
            g.items.push(id.clone())
        } else {
            self.root.push(id.clone())
        }
        Some(id)
    }
    pub fn group(&mut self, name: String) -> String {
        let id = format!("g:{}", Uuid::new_v4());
        self.groups.insert(
            id.clone(),
            Group {
                name,
                items: vec![],
            },
        );
        self.root.push(id.clone());
        id
    }
    pub fn forget(&mut self, k: &str) {
        if let Some(g) = self.groups.remove(k) {
            if let Some(i) = self.root.iter().position(|v| v == k) {
                self.root.splice(i..=i, g.items);
            }
        } else {
            self.repos.remove(k);
            self.root.retain(|v| v != k);
            for g in self.groups.values_mut() {
                g.items.retain(|v| v != k)
            }
        }
        self.closed.remove(k);
        self.expanded.remove(k);
    }
    pub fn move_to(&mut self, keys: &[String], target: &str, zone: i8) {
        // An empty target is the explicit drop area at the end of the root.
        if keys.iter().any(|k| k == target)
            || (!target.is_empty()
                && !self.groups.contains_key(target)
                && !self.repos.contains_key(target))
        {
            return;
        }
        let parent = if zone == 0 {
            if !self.groups.contains_key(target) {
                return;
            }
            Some(target.to_string())
        } else {
            self.groups
                .iter()
                .find(|(_, g)| g.items.iter().any(|v| v == target))
                .map(|(k, _)| k.clone())
        };
        if parent.is_some() && keys.iter().any(|k| self.groups.contains_key(k)) {
            return;
        }
        let moved: Vec<_> = self
            .root
            .iter()
            .flat_map(|k| {
                std::iter::once(k)
                    .chain(self.groups.get(k).into_iter().flat_map(|g| g.items.iter()))
            })
            .filter(|v| keys.contains(v))
            .cloned()
            .collect();
        self.root.retain(|k| !keys.contains(k));
        for g in self.groups.values_mut() {
            g.items.retain(|k| !keys.contains(k))
        }
        let list = if let Some(p) = parent {
            self.closed.remove(&p);
            &mut self.groups.get_mut(&p).unwrap().items
        } else {
            &mut self.root
        };
        let i = list
            .iter()
            .position(|v| v == target)
            .map(|i| i + usize::from(zone > 0))
            .unwrap_or(list.len());
        list.splice(i..i, moved);
    }
}

// Chromium's file origin stores values as Latin-1 or UTF-16LE. Never acquire the live DB lock.
fn storage(dir: &Path) -> Result<HashMap<String, String>, String> {
    use rusty_leveldb::{DB, LdbIterator, Options};
    let src = dir.join("Local Storage/leveldb");
    let mut out = HashMap::new();
    if !src
        .join("CURRENT")
        .try_exists()
        .map_err(|e| e.to_string())?
    {
        return Ok(out);
    }
    let tmp = tempfile::tempdir().map_err(|e| e.to_string())?;
    for file in fs::read_dir(src).map_err(|e| e.to_string())? {
        let file = file.map_err(|e| e.to_string())?;
        if file.file_type().map_err(|e| e.to_string())?.is_file() && file.file_name() != "LOCK" {
            fs::copy(file.path(), tmp.path().join(file.file_name())).map_err(|e| e.to_string())?;
        }
    }
    let err = |_| "无法读取旧版布局，请退出 Electron 后再试".to_string();
    let mut db = DB::open(
        tmp.path(),
        Options {
            create_if_missing: false,
            ..Default::default()
        },
    )
    .map_err(err)?;
    let mut it = db.new_iter().map_err(err)?;
    while let Some((key, v)) = it.next() {
        let Some(bytes) = key.strip_prefix(b"_file://\0\x01gitboard-") else {
            continue;
        };
        let data = match v.split_first() {
            Some((1, b)) => b.iter().copied().map(char::from).collect(),
            Some((0, b)) => String::from_utf16(
                &b.chunks_exact(2)
                    .map(|c| u16::from_le_bytes([c[0], c[1]]))
                    .collect::<Vec<_>>(),
            )
            .map_err(|_| "旧版文字损坏")?,
            _ => continue,
        };
        out.insert(format!("gitboard-{}", String::from_utf8_lossy(bytes)), data);
    }
    Ok(out)
}

pub fn sourcetree(file: &Path) -> Result<Board, String> {
    use plist::Value as P;
    let archive = P::from_file(file).map_err(|_| "未找到可读取的 SourceTree 书签")?;
    let map = archive.as_dictionary().ok_or("无效书签")?;
    let pool = map
        .get("$objects")
        .and_then(P::as_array)
        .ok_or("缺少对象")?;
    let resolve = |v: Option<&P>| {
        v.and_then(P::as_uid)
            .and_then(|i| pool.get(i.get() as usize))
    };
    let children = |v: Option<&P>| {
        resolve(v)
            .and_then(P::as_dictionary)
            .and_then(|d| d.get("NS.objects"))
            .and_then(P::as_array)
            .into_iter()
            .flatten()
    };
    let root = map
        .get("$top")
        .and_then(P::as_dictionary)
        .and_then(|d| d.get("root"));
    let mut pending: Vec<_> = children(root).rev().map(|v| (v, None::<String>)).collect();
    let mut seen = HashSet::new();
    let mut result = Board::default();
    while let Some((uid, parent)) = pending.pop() {
        if !seen.insert(uid.as_uid().map(|i| i.get())) {
            continue;
        }
        let Some(d) = resolve(Some(uid)).and_then(P::as_dictionary) else {
            continue;
        };
        let text = |k: &str| {
            resolve(d.get(k))
                .and_then(P::as_string)
                .filter(|v| *v != "$null")
                .unwrap_or("")
                .to_owned()
        };
        let name = text("name");
        let path = text("path");
        if path.is_empty() {
            let g = parent.unwrap_or_else(|| {
                result.group(if name.is_empty() {
                    "未命名分组".into()
                } else {
                    name
                })
            });
            if d.get("isExpanded").and_then(P::as_boolean) == Some(false) {
                result.closed.insert(g.clone());
            }
            pending.extend(
                children(d.get("children"))
                    .rev()
                    .map(|v| (v, Some(g.clone()))),
            )
        } else {
            result.add(path, name, parent.as_deref());
        }
    }
    if result.repos.is_empty() {
        return Err("未发现书签，保留现有布局".into());
    }
    Ok(result)
}
impl Board {
    pub fn merge(&mut self, other: Board, replace: bool) {
        let existing = std::mem::take(&mut self.repos);
        if replace {
            self.root.clear();
            self.groups.clear();
            self.closed.clear();
            self.expanded.clear()
        } else {
            self.repos = existing.clone()
        }
        for k in &other.root {
            let group = other.groups.get(k);
            let target = group.map(|g| {
                self.groups
                    .iter()
                    .find(|(_, cur)| cur.name == g.name)
                    .map(|(k, _)| k.clone())
                    .unwrap_or_else(|| self.group(g.name.clone()))
            });
            if let Some(id) = &target
                && other.closed.contains(k)
            {
                self.closed.insert(id.clone());
            }
            for i in group
                .map(|g| g.items.as_slice())
                .unwrap_or(std::slice::from_ref(k))
            {
                let r = &other.repos[i];
                if let Some(id) = self.add(r.path.clone(), r.name.clone(), target.as_deref())
                    && let Some(old) = existing.values().find(|v| v.path == r.path)
                {
                    let new = self.repos.get_mut(&id).unwrap();
                    new.kind = old.kind.clone();
                    new.alias = old.alias.clone();
                    new.fetched = old.fetched;
                }
            }
        }
    }
}

#[test]
fn migrate_and_reorder() {
    use serde_json::json;
    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path().join("GitBoard Electron/Local Storage/leveldb");
    fs::create_dir_all(&dir).unwrap();
    let old = json!({"groups":[{"id":"a","name":"A","repos":[{"id":"1","path":"/one"}]}],"ungroupedRepos":[{"id":"2","path":"/two"}]});
    fs::create_dir(tmp.path().join("GitBoard")).unwrap();
    fs::write(tmp.path().join("GitBoard/board.json"), old.to_string()).unwrap();
    {
        let mut db = rusty_leveldb::DB::open(&dir, Default::default()).unwrap();
        let mut alias = vec![0];
        alias.extend(r#"{"1":"一"}"#.encode_utf16().flat_map(u16::to_le_bytes));
        db.put(b"_file://\0\x01gitboard-repository-aliases-v1", &alias)
            .unwrap();
        db.put(b"_file://\0\x01gitboard-electron-layout-v1",b"\x01{\"root\":[\"r:2\",\"g:a\"],\"groups\":{\"g:a\":{\"name\":\"A\",\"items\":[\"r:1\"]}}}").unwrap();
        db.flush().unwrap();
    }
    let file = tmp.path().join("rust/board.json");
    let mut b = Board::load(&file, tmp.path()).unwrap();
    assert_eq!(b.ordered(), ["r:2", "r:1"]);
    assert_eq!(b.repos["r:1"].label(), "一");
    let g = b.group("new".into());
    b.move_to(&["r:1".into(), "r:2".into()], &g, 0);
    b.save(&file).unwrap();
    let mut saved = Board::load(&file, tmp.path()).unwrap();
    assert_eq!(saved.groups[&g].items, ["r:2", "r:1"]);
    saved.forget(&g);
    assert!(saved.valid());
    assert_eq!(saved.ordered(), ["r:2", "r:1"]);
}
