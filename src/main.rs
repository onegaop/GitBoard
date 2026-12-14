mod backend;
mod removal;
mod snapshot;
mod store;
mod ui;
use gpui_kit::component::{
    Theme, ThemeMode, VirtualListScrollHandle,
    command::CommandState,
    input::{InputEvent, InputState},
};
use gpui_kit::{prelude::*, *};
use notify::Watcher;
use snapshot::{Snapshot, now};
use std::{
    collections::{HashMap, HashSet},
    path::PathBuf,
    sync::mpsc::{self, Receiver, Sender},
    thread,
    time::{Duration, Instant},
};
use store::{Board, basename};
type Id = String;
type Cx<'a> = Context<'a, Workbench>;
#[derive(Clone, PartialEq, Eq, Debug)]
struct Row(Id, Option<String>);
#[derive(Default, Clone)]
enum Panel {
    #[default]
    Closed,
    Settings,
    Palette,
    Details(Row),
    Group(Id),
    Edit(Id),
    Forget(Id),
    Remote,
    Confirm(Vec<Id>),
    Report,
    Replace,
    Checking(Id, String),
    Delete(Id, String, Box<removal::Review>),
    Message(String),
}
enum Event {
    Read(Id, Result<Snapshot, String>),
    Running(Id),
    Fetched(Id, Result<bool, String>),
    Added(Option<Id>, Vec<Result<String, String>>),
    Reviewed(Id, String, Result<removal::Review, String>),
    Removed(Id, Result<(), String>),
    Error(String),
    Changed,
}
#[derive(Clone)]
enum Phase {
    Waiting,
    Running,
    Ok,
    Skip,
    Unavailable,
    Failure(String),
}
struct Report {
    rows: Vec<(Id, String, Phase)>,
    start: i64,
    finish: i64,
}
struct Workbench {
    board: Board,
    file: PathBuf,
    data: HashMap<Id, Snapshot>,
    tx: Sender<Event>,
    rx: Receiver<Event>,
    pending: HashSet<Id>,
    again: HashSet<Id>,
    removing: bool,
    report: Option<Report>,
    fetch_notice: Option<(String, bool)>,
    last_manual: Option<Report>,
    manual: bool,
    next: Instant,
    watch: Option<notify::RecommendedWatcher>,
    watch_paths: HashSet<String>,
    changed: Option<Instant>,
    focus: FocusHandle,
    search: Entity<InputState>,
    edit: Entity<InputState>,
    filter: usize,
    query: String,
    by_status: bool,
    collapsed: HashSet<String>,
    hidden: HashSet<String>,
    quiet: HashSet<String>,
    selected: Vec<Id>,
    current: Option<Row>,
    panel: Panel,
    notice: String,
    target: Option<(Id, i8)>,
    commands: Entity<CommandState>,
    scroll: VirtualListScrollHandle,
    prior: Point<Pixels>,
    dark: bool,
}
fn toggle(set: &mut HashSet<String>, key: &str) {
    if !set.remove(key) {
        set.insert(key.into());
    }
}
fn parallel(
    jobs: Vec<(Id, String)>,
    limit: usize,
    work: impl Fn(Id, String) + Send + Sync + 'static,
) {
    if jobs.is_empty() {
        return;
    }
    thread::spawn(move || {
        let queue = std::sync::Mutex::new(jobs.into_iter());
        thread::scope(|scope| {
            for _ in 0..limit {
                scope.spawn(|| {
                    loop {
                        let job = queue.lock().unwrap().next();
                        let Some((k, p)) = job else { break };
                        work(k, p)
                    }
                });
            }
        });
    });
}
impl Workbench {
    fn new(board: Board, file: PathBuf, w: &mut Window, cx: &mut Cx) -> Self {
        let focus = cx.focus_handle();
        focus.focus(w, cx);
        let search = cx.new(|cx| InputState::new(w, cx).placeholder("搜索仓库、路径或分支    ⌘F"));
        let edit = cx.new(|cx| InputState::new(w, cx).placeholder("输入名称"));
        cx.subscribe_in(&search, w, |s: &mut Self, input, e, w, cx| match e {
            InputEvent::Change => {
                s.change_filter(s.filter, input.read(cx).value().trim().to_lowercase());
                cx.notify()
            }
            InputEvent::PressEnter { .. } => {
                s.focus.focus(w, cx);
                s.navigate(1, false);
                cx.notify()
            }
            _ => (),
        })
        .detach();
        cx.subscribe_in(&edit, w, |s: &mut Self, _, e, w, cx| {
            if matches!(e, InputEvent::PressEnter { .. }) {
                s.submit(w, cx);
                cx.notify()
            }
        })
        .detach();
        cx.observe_window_activation(w, |s: &mut Self, w, _| {
            if w.is_window_active() && s.pending.is_empty() {
                s.refresh(s.board.ordered())
            }
        })
        .detach();
        cx.observe_window_appearance(w, |s: &mut Self, w, cx| s.appearance(w, cx))
            .detach();
        let (tx, rx) = mpsc::channel();
        let send = tx.clone();
        let watch = notify::recommended_watcher(move |e: notify::Result<notify::Event>| {
            if let Ok(e) = e
                && !e.kind.is_access()
                && e.paths.iter().any(|p| {
                    let path = p.to_string_lossy();
                    !path.ends_with(".lock")
                        && !path.contains("/.git/objects/")
                        && !path.contains("/.git/logs/")
                        && !path.contains("/node_modules/")
                        && !path.contains("/target/")
                })
            {
                let _ = send.send(Event::Changed);
            }
        })
        .ok();
        let mut s = Self {
            board,
            file,
            focus,
            search,
            edit,
            tx,
            rx,
            watch,
            watch_paths: Default::default(),
            changed: None,
            removing: false,
            pending: Default::default(),
            again: Default::default(),
            data: Default::default(),
            report: None,
            fetch_notice: None,
            last_manual: None,
            manual: false,
            next: Instant::now() + Duration::from_secs(900),
            filter: 0,
            query: String::new(),
            by_status: false,
            collapsed: Default::default(),
            hidden: Default::default(),
            quiet: Default::default(),
            current: None,
            selected: vec![],
            panel: Panel::Closed,
            notice: String::new(),
            target: None,
            commands: cx.new(|cx| CommandState::new(w, cx)),
            scroll: VirtualListScrollHandle::new(),
            prior: Default::default(),
            dark: false,
        };
        s.appearance(w, cx);
        s.refresh(s.board.ordered());
        cx.spawn(async move |this, cx| {
            loop {
                cx.background_executor()
                    .timer(Duration::from_millis(120))
                    .await;
                if this.update(cx, |s, cx| s.tick(cx)).is_err() {
                    break;
                }
            }
        })
        .detach();
        s
    }
    fn appearance(&mut self, w: &mut Window, cx: &mut Cx) {
        self.dark = match self.board.theme.as_str() {
            "dark" => true,
            "light" => false,
            _ => matches!(
                w.appearance(),
                WindowAppearance::Dark | WindowAppearance::VibrantDark
            ),
        };
        Theme::change(
            if self.dark {
                ThemeMode::Dark
            } else {
                ThemeMode::Light
            },
            Some(w),
            cx,
        );
        ui::apply_theme(self.dark, cx);
        cx.notify()
    }
    fn save(&mut self) {
        if let Err(e) = self.board.save(&self.file) {
            self.notice = e.clone();
            self.panel = Panel::Message(e)
        }
    }
    fn refresh(&mut self, ids: Vec<Id>) {
        let jobs = ids
            .into_iter()
            .filter_map(|k| {
                let r = self.board.repos.get(&k)?;
                self.data.entry(k.clone()).or_default();
                if !self.pending.insert(k.clone()) {
                    self.again.insert(k);
                    return None;
                }
                Some((k, r.path.clone()))
            })
            .collect();
        let tx = self.tx.clone();
        parallel(jobs, 4, move |k, p| {
            let _ = tx.send(Event::Read(k, Snapshot::read(&p)));
        })
    }
    fn update_watch(&mut self) {
        let Some(w) = &mut self.watch else { return };
        let paths: HashSet<_> = self
            .data
            .iter()
            .filter(|(k, _)| self.board.repos.contains_key(*k))
            .flat_map(|(_, s)| {
                s.trees
                    .iter()
                    .filter(|t| !t.missing && t.path != "/")
                    .map(|t| t.path.clone())
            })
            .collect();
        for p in self.watch_paths.difference(&paths) {
            let _ = w.unwatch(p.as_ref());
        }
        for p in paths.difference(&self.watch_paths) {
            if w.watch(p.as_ref(), notify::RecursiveMode::Recursive)
                .is_err()
            {
                self.notice = "部分目录监听不可用，请手动刷新".into()
            }
        }
        self.watch_paths = paths;
    }
    fn fetching(&self) -> bool {
        self.report.as_ref().is_some_and(|r| r.finish == 0)
    }
    fn fetch(&mut self, ids: Vec<Id>, manual: bool) {
        if self.fetching() {
            self.manual |= manual;
            if manual {
                self.panel = Panel::Report
            }
            return;
        }
        if self.removing {
            self.notice = "正在清理工作树，请稍后再试".into();
            return;
        }
        let mut paths = HashSet::new();
        let jobs: Vec<_> = ids
            .into_iter()
            .filter_map(|k| {
                let p = self.board.repos.get(&k)?.path.clone();
                paths.insert(p.clone()).then_some((k, p))
            })
            .collect();
        if jobs.is_empty() {
            self.panel = Panel::Message("没有可获取的仓库".into());
            return;
        }
        if self.manual {
            self.last_manual = self.report.take()
        }
        self.manual = manual;
        self.report = Some(Report {
            rows: jobs
                .iter()
                .map(|(k, _)| {
                    (
                        k.clone(),
                        self.board.repos[k].label().to_string(),
                        Phase::Waiting,
                    )
                })
                .collect(),
            start: now(),
            finish: 0,
        });
        if manual {
            self.panel = Panel::Report
        }
        let tx = self.tx.clone();
        parallel(jobs, 2, move |k, p| {
            let _ = tx.send(Event::Running(k.clone()));
            let _ = tx.send(Event::Fetched(k, backend::fetch(&p)));
        });
    }
    fn tick(&mut self, cx: &mut Cx) {
        let mut dirty = false;
        let mut watch = false;
        while let Ok(e) = self.rx.try_recv() {
            dirty = true;
            match e {
                Event::Read(k, result) => {
                    self.pending.remove(&k);
                    if !self.board.repos.contains_key(&k) {
                        self.again.remove(&k);
                        watch = true;
                        continue;
                    }
                    match result {
                        Ok(s) => {
                            self.data.insert(k.clone(), s);
                        }
                        Err(e) => self.data.entry(k.clone()).or_default().error = e,
                    }
                    if self.again.remove(&k) {
                        self.refresh(vec![k])
                    }
                    watch = true;
                }
                Event::Running(k) => {
                    if let Some(r) = &mut self.report {
                        for (id, _, s) in &mut r.rows {
                            if k == *id {
                                *s = Phase::Running
                            }
                        }
                    }
                }
                Event::Fetched(k, result) => {
                    if let Some(r) = &mut self.report {
                        for (id, _, s) in &mut r.rows {
                            if k == *id {
                                *s = match &result {
                                    Ok(true) => {
                                        if let Some(repo) = self.board.repos.get_mut(id) {
                                            repo.fetched = now()
                                        }
                                        Phase::Ok
                                    }
                                    Ok(false) => Phase::Skip,
                                    Err(e) if e == "本地仓库不可用" => Phase::Unavailable,
                                    Err(e) => Phase::Failure(e.clone()),
                                }
                            }
                        }
                        if r.rows
                            .iter()
                            .all(|v| !matches!(v.2, Phase::Waiting | Phase::Running))
                        {
                            r.finish = now();
                            let ids = r.rows.iter().map(|v| v.0.clone()).collect();
                            self.notice = format!(
                                "获取完成 · 成功 {}  失败 {}  跳过 {}",
                                r.rows.iter().filter(|v| matches!(v.2, Phase::Ok)).count(),
                                r.rows
                                    .iter()
                                    .filter(|v| matches!(v.2, Phase::Failure(_)))
                                    .count(),
                                r.rows
                                    .iter()
                                    .filter(|v| matches!(v.2, Phase::Skip | Phase::Unavailable))
                                    .count()
                            );
                            if self.manual && !matches!(self.panel, Panel::Report) {
                                self.fetch_notice = Some((
                                    self.notice.clone(),
                                    r.rows.iter().any(|v| matches!(v.2, Phase::Failure(_))),
                                ));
                            }
                            self.save();
                            self.refresh(ids);
                        }
                    }
                }
                Event::Changed => {
                    self.changed.get_or_insert(Instant::now());
                }
                Event::Error(e) => self.panel = Panel::Message(e),
                Event::Added(group, results) => {
                    if let Some(g) = &group {
                        self.board.closed.remove(g);
                    }
                    let mut ids = vec![];
                    let mut rejected = 0;
                    for result in results {
                        if let Some(id) = result
                            .ok()
                            .and_then(|p| self.board.add(p, String::new(), group.as_deref()))
                        {
                            ids.push(id)
                        } else {
                            rejected += 1
                        }
                    }
                    self.notice = format!("添加 {} 个仓库 · 重复或不可用 {rejected}", ids.len());
                    self.save();
                    self.refresh(ids)
                }
                Event::Reviewed(k, path, result) => {
                    if matches!(&self.panel,Panel::Checking(id,p) if *id==k&&*p==path) {
                        self.panel = match result {
                            Ok(r) => Panel::Delete(k, path, Box::new(r)),
                            Err(e) => Panel::Message(e),
                        }
                    }
                }
                Event::Removed(k, result) => {
                    self.removing = false;
                    match result {
                        Ok(()) => self.notice = "已移除附属工作树，保留本地分支".into(),
                        Err(e) => self.panel = Panel::Message(e),
                    }
                    self.refresh(vec![k])
                }
            }
        }
        if watch && self.pending.is_empty() {
            self.update_watch()
        }
        if self
            .changed
            .is_some_and(|t| t.elapsed() > Duration::from_secs(2))
            && self.pending.is_empty()
            && !self.fetching()
            && !self.removing
        {
            self.changed = None;
            self.refresh(self.board.ordered());
            dirty = true
        }
        if self.board.auto
            && Instant::now() >= self.next
            && !self.board.repos.is_empty()
            && !self.removing
            && !matches!(self.panel, Panel::Checking(..) | Panel::Delete(..))
        {
            self.next = Instant::now() + Duration::from_secs(900);
            self.fetch(self.board.ordered(), false);
            dirty = true
        }
        if dirty {
            cx.notify()
        }
    }
    fn add(&self, paths: Vec<PathBuf>, group: Option<Id>) {
        let tx = self.tx.clone();
        thread::spawn(move || {
            let _ = tx.send(Event::Added(
                group,
                paths
                    .iter()
                    .map(|p| backend::resolve(p.to_str().unwrap_or_default()))
                    .collect(),
            ));
        });
    }
    fn pick(&mut self, custom: bool, cx: &mut Cx) {
        let group = if let Panel::Group(k) = &self.panel {
            Some(k.clone())
        } else {
            None
        };
        let response = cx.prompt_for_paths(PathPromptOptions {
            files: custom,
            directories: true,
            multiple: !custom,
            prompt: Some(
                if custom {
                    "选择终端应用"
                } else {
                    "添加仓库"
                }
                .into(),
            ),
        });
        cx.spawn(async move |this, cx| {
            if let Ok(Ok(Some(paths))) = response.await {
                let _ = this.update(cx, |s, cx| {
                    if custom {
                        if let Some(p) = paths
                            .first()
                            .and_then(|p| p.to_str())
                            .filter(|p| p.ends_with(".app") && backend::installed(p))
                        {
                            s.board.custom = p.into();
                            s.board.terminal = "custom".into();
                            s.save()
                        } else {
                            s.notice = "请选择有效的 .app".into()
                        }
                    } else {
                        s.panel = Panel::Closed;
                        s.add(paths, group)
                    }
                    cx.notify()
                });
            }
        })
        .detach();
    }
    fn import(&mut self, replace: bool) {
        match store::sourcetree(&store::support().join("SourceTree/browser.plist")) {
            Ok(b) => {
                self.board.merge(b, replace);
                self.current = None;
                self.selected.clear();
                self.data.retain(|k, _| self.board.repos.contains_key(k));
                self.panel = Panel::Closed;
                self.save();
                self.refresh(self.board.ordered())
            }
            Err(e) => self.panel = Panel::Message(e),
        }
    }
    fn launch(&self, path: String, app: String) {
        let tx = self.tx.clone();
        thread::spawn(move || {
            if let Err(e) = backend::open(&path, &app) {
                let _ = tx.send(Event::Error(e));
            }
        });
    }
    fn terminal(&self) -> String {
        if self.board.terminal == "custom" {
            self.board.custom.clone()
        } else {
            self.board.terminal.clone()
        }
    }
    fn review(&mut self, k: Id, path: String, missing: bool) {
        if self.fetching() || self.removing {
            self.panel = Panel::Message("请等待当前操作完成后再核验".into());
            return;
        }
        let Some(repo) = self.board.repos.get(&k) else {
            return;
        };
        let root = repo.path.clone();
        self.panel = Panel::Checking(k.clone(), path.clone());
        let tx = self.tx.clone();
        thread::spawn(move || {
            let result = removal::inspect(&root, &path, missing);
            let _ = tx.send(Event::Reviewed(k, path, result));
        });
    }
    fn delete(&mut self) {
        if let Panel::Delete(k, _, r) = std::mem::take(&mut self.panel)
            && !self.fetching()
            && !self.removing
            && self.board.repos.contains_key(&k)
        {
            self.removing = true;
            let tx = self.tx.clone();
            thread::spawn(move || {
                let _ = tx.send(Event::Removed(k, removal::remove(*r)));
            });
        }
    }
    fn edit(&mut self, k: String, w: &mut Window, cx: &mut Cx) {
        let v = self
            .board
            .groups
            .get(&k)
            .map(|g| g.name.clone())
            .or_else(|| self.board.repos.get(&k).map(|r| r.alias.clone()))
            .unwrap_or_default();
        self.panel = Panel::Edit(k);
        self.notice.clear();
        self.edit.update(cx, |i, cx| {
            i.set_value(v, w, cx);
            i.focus(w, cx)
        });
    }
    fn submit(&mut self, w: &mut Window, cx: &mut Cx) {
        let Panel::Edit(k) = &self.panel else { return };
        let v = self.edit.read(cx).value().trim().to_string();
        let limit = if self.board.repos.contains_key(k) {
            60
        } else {
            40
        };
        if v.chars().count() > limit {
            self.notice = format!("名称不能超过 {limit} 个字符");
            return;
        }
        if let Some(r) = self.board.repos.get_mut(k) {
            r.alias = if v == r.name { String::new() } else { v }
        } else if v.is_empty()
            || self
                .board
                .groups
                .iter()
                .any(|(id, g)| id != k && g.name.to_lowercase() == v.to_lowercase())
        {
            self.notice = "分组名不能为空或重复".into();
            return;
        } else if let Some(g) = self.board.groups.get_mut(k) {
            g.name = v
        } else {
            self.board.group(v);
        }
        self.panel = Panel::Closed;
        self.notice.clear();
        self.focus.focus(w, cx);
        self.save()
    }
}
actions!(
    gitboard,
    [
        Quit,
        ShowCommands,
        AddRepo,
        FindRepo,
        Refresh,
        Preferences,
        NewGroup,
        FetchAll
    ]
);
// GPUI uses the CoreGraphics display ID on macOS.
#[link(name = "CoreGraphics", kind = "framework")]
unsafe extern "C" {
    fn CGDisplayIsBuiltin(id: u32) -> u32;
    fn CGDisplayIsInMirrorSet(id: u32) -> u32;
}
fn main() {
    let base = store::support();
    let file = base.join("GitBoard Rust/board.json");
    let board = Board::load(&file, &base);
    if std::env::args().nth(1).as_deref() == Some("--check-import") {
        match board {
            Ok(b) => println!(
                "仓库 {}，分组 {}，别名 {}，有获取记录 {}，布局完整 {}",
                b.repos.len(),
                b.groups.len(),
                b.repos.values().filter(|r| !r.alias.is_empty()).count(),
                b.repos.values().filter(|r| r.fetched > 0).count(),
                b.valid()
            ),
            Err(e) => {
                eprintln!("{e}");
                std::process::exit(1)
            }
        }
        return;
    }
    gpui_kit::application()
        .with_assets(gpui_kit::assets::Assets)
        .run(move |cx| {
            gpui_kit::init(cx);
            cx.on_action(|_: &Quit, cx| cx.quit());
            cx.bind_keys([
                KeyBinding::new("cmd-q", Quit, None),
                KeyBinding::new("cmd-k", ShowCommands, None),
                KeyBinding::new("cmd-o", AddRepo, None),
                KeyBinding::new("cmd-r", Refresh, None),
                KeyBinding::new("cmd-f", FindRepo, None),
                KeyBinding::new("cmd-,", Preferences, None),
            ]);
            cx.set_menus(vec![
                Menu {
                    disabled: false,
                    name: "GitBoard".into(),
                    items: vec![
                        MenuItem::action("命令面板…", ShowCommands),
                        MenuItem::action("设置…", Preferences),
                        MenuItem::separator(),
                        MenuItem::action("退出 GitBoard", Quit),
                    ],
                },
                Menu {
                    disabled: false,
                    name: "仓库".into(),
                    items: vec![
                        MenuItem::action("添加本地仓库…", AddRepo),
                        MenuItem::action("新建分组…", NewGroup),
                        MenuItem::action("搜索", FindRepo),
                        MenuItem::action("刷新本地", Refresh),
                        MenuItem::action("获取全部远端…", FetchAll),
                    ],
                },
            ]);
            cx.on_window_closed(|cx, _| {
                if cx.windows().is_empty() {
                    cx.quit()
                }
            })
            .detach();
            let external = std::env::args().any(|arg| arg == "--external");
            let display_id = if external {
                let Some(screen) = cx.displays().into_iter().find(|d| {
                    let Ok(id) = u32::try_from(u64::from(d.id())) else {
                        return false;
                    };
                    // SAFETY: The active display ID comes from CoreGraphics via GPUI.
                    unsafe { CGDisplayIsBuiltin(id) == 0 && CGDisplayIsInMirrorSet(id) == 0 }
                }) else {
                    eprintln!("没有可用的独立扩展屏");
                    cx.quit();
                    return;
                };
                Some(screen.id())
            } else {
                None
            };
            let bounds = Bounds::centered(display_id, size(px(1230.), px(790.)), cx);
            let options = WindowOptions {
                display_id,
                focus: !external,
                window_bounds: Some(WindowBounds::Windowed(bounds)),
                window_min_size: Some(size(px(900.), px(520.))),
                titlebar: Some(TitlebarOptions {
                    title: Some("GitBoard".into()),
                    ..Default::default()
                }),
                ..Default::default()
            };
            match board {
                Ok(board) => gpui_kit::open_window(options, cx, move |w, cx| {
                    if external && w.display(cx).map(|d| d.id()) != display_id {
                        eprintln!("窗口未匹配指定扩展屏");
                        cx.quit();
                    } else if external {
                        println!("已匹配独立扩展屏")
                    }
                    cx.new(|cx| Workbench::new(board, file, w, cx))
                })
                .detach_and_log_err(cx),
                Err(error) => {
                    gpui_kit::open_window(options, cx, move |_, cx| cx.new(|_| Failure(error)))
                        .detach_and_log_err(cx)
                }
            }
            if !external {
                cx.activate(true);
            }
        });
}
struct Failure(String);
impl Render for Failure {
    fn render(&mut self, _: &mut Window, _: &mut Context<Self>) -> impl IntoElement {
        div().size_full().bg(white()).p_8().child(self.0.clone())
    }
}
