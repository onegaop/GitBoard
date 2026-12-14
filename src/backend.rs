//! Git and macOS integrations. Never forward command stderr to the board.
use std::{
    collections::{HashMap, HashSet},
    io::{Read, Write},
    os::unix::process::CommandExt,
    path::{Path, PathBuf},
    process::{Command, Stdio},
    sync::{Condvar, Mutex},
    thread,
    time::{Duration, Instant},
};

#[derive(Clone, Debug, Default)]
pub struct Tree {
    pub path: String,
    pub branch: String,
    pub head: String,
    pub subject: String,
    pub upstream: String,
    pub error: String,
    pub date: i64,
    pub ahead: usize,
    pub behind: usize,
    pub staged: usize,
    pub unstaged: usize,
    pub conflicts: usize,
    pub untracked: usize,
    pub detached: bool,
    pub bare: bool,
    pub locked: bool,
    pub missing: bool,
    pub divergent: bool,
}

// Shared across refresh, remote fetching and deletion checks. Drop also releases on errors.
static ACTIVE: Mutex<usize> = Mutex::new(0);
static AVAILABLE: Condvar = Condvar::new();
struct Permit;
impl Permit {
    fn acquire() -> Self {
        let mut n = AVAILABLE
            .wait_while(ACTIVE.lock().unwrap(), |n| *n >= 5)
            .unwrap();
        *n += 1;
        Self
    }
}
impl Drop for Permit {
    fn drop(&mut self) {
        *ACTIVE.lock().unwrap() -= 1;
        AVAILABLE.notify_one();
    }
}

fn failure(stderr: &[u8]) -> String {
    let text = String::from_utf8_lossy(stderr).to_ascii_lowercase();
    let has = |words: &[&str]| words.iter().any(|w| text.contains(w));
    if has(&["timed out", "timeout"]) {
        "连接超时"
    } else if has(&[
        "authentication",
        "permission denied",
        "could not read username",
        "403",
        "401",
        "terminal prompts disabled",
    ]) {
        "认证或权限不足"
    } else if has(&[
        "could not resolve",
        "failed to connect",
        "connection",
        "network is unreachable",
    ]) {
        "网络连接失败"
    } else if has(&["not a git repository"]) {
        "非 Git 仓库"
    } else if has(&["not found", "does not appear to be a git repository"]) {
        "仓库不可用"
    } else if has(&["cannot lock ref"]) {
        "更新引用失败"
    } else {
        "Git 操作失败，请检查仓库或远端配置"
    }
    .into()
}

const MAX_OUTPUT: u64 = 12 * 1024 * 1024;

fn drain(pipe: impl Read) -> std::io::Result<Vec<u8>> {
    let mut bytes = vec![];
    pipe.take(MAX_OUTPUT + 1).read_to_end(&mut bytes)?;
    Ok(bytes)
}

fn execute(cmd: &mut Command, input: &[u8], seconds: u64) -> Result<Vec<u8>, String> {
    let _slot = Permit::acquire();
    let mut child = cmd
        .process_group(0)
        .stdin(if input.is_empty() {
            Stdio::null()
        } else {
            Stdio::piped()
        })
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|_| "无法启动本地命令")?;
    let stdout = child.stdout.take().unwrap();
    let stderr = child.stderr.take().unwrap();
    let out = thread::spawn(move || drain(stdout));
    let err = thread::spawn(move || drain(stderr));
    let writer = child.stdin.take().map(|mut stdin| {
        let data = input.to_vec();
        thread::spawn(move || stdin.write_all(&data))
    });

    // Wait for pipes too. An SSH helper may keep a descriptor open after Git exits.
    let deadline = Instant::now() + Duration::from_secs(seconds);
    let status = loop {
        if out.is_finished()
            && err.is_finished()
            && writer.as_ref().is_none_or(|w| w.is_finished())
            && let Ok(Some(status)) = child.try_wait()
        {
            break status;
        }
        if Instant::now() >= deadline {
            // SAFETY: the unreaped child leads a new process group, never our own.
            unsafe {
                libc::kill(-(child.id() as i32), libc::SIGKILL);
            }
            let _ = child.wait();
            return Err("操作超时".into());
        }
        thread::sleep(Duration::from_millis(3));
    };
    let read = |handle: thread::JoinHandle<std::io::Result<Vec<u8>>>| {
        handle
            .join()
            .ok()
            .and_then(Result::ok)
            .ok_or("无法读取命令结果")
    };
    let output = read(out)?;
    let errors = read(err)?;
    if output.len() as u64 > MAX_OUTPUT || errors.len() as u64 > MAX_OUTPUT {
        return Err("命令输出超过安全上限".into());
    }
    if !status.success() {
        return Err(failure(&errors));
    }
    if writer.is_some_and(|w| !matches!(w.join(), Ok(Ok(())))) {
        return Err("命令输入未送达".into());
    }
    Ok(output)
}

fn run_git(path: &str, args: &[&str], input: &[u8], remote: bool) -> Result<Vec<u8>, String> {
    if !Path::new(path).is_absolute() {
        return Err("需要绝对路径".into());
    }
    let mut cmd = Command::new("/usr/bin/git");
    // In particular do not inherit a hook's GIT_DIR, index, alternate object store
    // or GIT_CONFIG_* overrides. Keep the user's SSH/credential configuration for Fetch.
    for (key, _) in std::env::vars_os() {
        let name = key.as_encoded_bytes();
        if name.starts_with(b"GIT_") && !(remote && name.starts_with(b"GIT_SSH")) {
            cmd.env_remove(key);
        }
    }
    // Keep synthetic repository fixtures independent of personal Git settings and URL rewrites.
    #[cfg(test)]
    cmd.env("GIT_CONFIG_GLOBAL", "/dev/null")
        .env("GIT_CONFIG_NOSYSTEM", "1");
    cmd.env("LC_ALL", "C")
        .env("GIT_OPTIONAL_LOCKS", "0")
        .env("GIT_TERMINAL_PROMPT", "0")
        .env("GIT_NO_LAZY_FETCH", "1")
        .env("GIT_NO_REPLACE_OBJECTS", "1")
        .env("GIT_GRAFT_FILE", "/dev/null")
        .env(
            "GIT_ALLOW_PROTOCOL",
            if remote {
                "http:https:ssh:git:file"
            } else {
                ""
            },
        )
        .args([
            "-c",
            "core.fsmonitor=false",
            "-c",
            "core.hooksPath=/dev/null",
            "-c",
            "advice.graftFileDeprecated=false",
            "-C",
            path,
        ])
        .args(args);
    execute(&mut cmd, input, if remote { 25 } else { 8 })
}

pub fn git_input(path: &str, args: &[&str], input: &[u8]) -> Result<String, String> {
    String::from_utf8(run_git(path, args, input, false)?)
        .map_err(|_| "Git 输出不是有效 UTF-8".into())
}
pub fn git(path: &str, args: &[&str]) -> Result<String, String> {
    git_input(path, args, &[])
}

fn list(path: &str) -> Result<Vec<Tree>, String> {
    let raw = git(path, &["worktree", "list", "--porcelain", "-z"])?;
    let mut trees = vec![];
    for field in raw.split('\0') {
        if let Some(dir) = field.strip_prefix("worktree ") {
            if !Path::new(dir).is_absolute() {
                return Err("工作树路径无效".into());
            }
            trees.push(Tree {
                path: dir.into(),
                branch: "—".into(),
                ..Default::default()
            });
        } else if let Some(t) = trees.last_mut() {
            match field.split_once(' ').unwrap_or((field, "")) {
                ("HEAD", oid) => t.head = oid.into(),
                ("branch", name) => {
                    t.branch = name.strip_prefix("refs/heads/").unwrap_or(name).into()
                }
                ("detached", _) => t.detached = true,
                ("bare", _) => t.bare = true,
                ("locked", _) => t.locked = true,
                ("prunable", _) => t.missing = true,
                _ => (),
            }
        }
    }
    if trees.is_empty() {
        return Err("工作树列表为空".into());
    }
    Ok(trees)
}

pub fn resolve(path: &str) -> Result<String, String> {
    if git(path, &["rev-parse", "--is-inside-work-tree"])?.trim() != "true" {
        return Err("请选择 Git 工作目录".into());
    }
    let trees = list(path)?;
    if trees[0].bare {
        return Err("不支持裸仓库".into());
    }
    Path::new(&trees[0].path)
        .canonicalize()
        .ok()
        .and_then(|p| p.into_os_string().into_string().ok())
        .ok_or_else(|| "主工作树不可用".into())
}

fn status(tree: &mut Tree) -> Result<(), String> {
    let dir = Path::new(&tree.path);
    if !dir.try_exists().map_err(|_| "无法读取目录")? || tree.missing {
        tree.missing = true;
        return Ok(());
    }
    if tree.bare {
        tree.branch = "(bare)".into();
        return Ok(());
    }
    if !dir.join(".git").exists() {
        return Err("工作树元数据不可用".into());
    }
    // Filenames may contain newlines, non-UTF8 bytes, or look like status records.
    let raw = run_git(
        &tree.path,
        &[
            "status",
            "--porcelain=v2",
            "-z",
            "--branch",
            "--ahead-behind",
            "--untracked-files=normal",
            "--ignore-submodules=none",
        ],
        &[],
        false,
    )?;
    let mut entries = raw.split(|c| *c == 0);
    while let Some(entry) = entries.next() {
        match entry {
            [b'1' | b'2', b' ', x, y, ..] => {
                tree.staged += usize::from(*x != b'.');
                tree.unstaged += usize::from(*y != b'.');
                if entry[0] == b'2' {
                    entries.next();
                }
            }
            [b'?', b' ', ..] => tree.untracked += 1,
            [b'u', b' ', ..] => tree.conflicts += 1,
            [b'#', b' ', ..] => {
                let line = std::str::from_utf8(entry).map_err(|_| "分支名称编码无效")?;
                if let Some(oid) = line.strip_prefix("# branch.oid ") {
                    tree.head = if oid == "(initial)" {
                        String::new()
                    } else {
                        oid.into()
                    };
                } else if let Some(name) = line.strip_prefix("# branch.head ") {
                    tree.detached = name == "(detached)";
                    tree.branch = name.into();
                } else if let Some(name) = line.strip_prefix("# branch.upstream ") {
                    tree.upstream = name.into();
                } else if let Some((ahead, behind)) = line
                    .strip_prefix("# branch.ab +")
                    .and_then(|ab| ab.split_once(" -"))
                {
                    tree.ahead = ahead.parse().map_err(|_| "无法读取领先数")?;
                    tree.behind = behind.parse().map_err(|_| "无法读取落后数")?;
                    tree.divergent = true;
                }
            }
            _ => (),
        }
    }
    if tree.detached {
        tree.branch = format!("detached@{}", tree.head.get(..7).unwrap_or("HEAD"));
    }
    Ok(())
}

fn commits(path: &str, trees: &mut [Tree]) {
    let mut info = HashMap::new();
    let ids: HashSet<&str> = trees
        .iter()
        .map(|t| t.head.as_str())
        .filter(|oid| matches!(oid.len(), 40 | 64) && oid.bytes().all(|b| b.is_ascii_hexdigit()))
        .collect();
    for batch in ids.into_iter().collect::<Vec<_>>().chunks(128) {
        let mut args = vec![
            "log",
            "--no-walk=unsorted",
            "-z",
            "--format=%H%x00%ct%x00%s",
        ];
        args.extend_from_slice(batch);
        args.push("--");
        if let Ok(raw) = run_git(path, &args, &[], false) {
            let values = String::from_utf8_lossy(&raw);
            for fields in values.split('\0').collect::<Vec<_>>().chunks_exact(3) {
                info.insert(
                    fields[0].to_owned(),
                    (fields[1].parse().unwrap_or_default(), fields[2].to_owned()),
                );
            }
        }
    }
    for tree in trees {
        if let Some((date, subject)) = info.get(&tree.head) {
            tree.date = *date;
            tree.subject.clone_from(subject);
        }
    }
}

pub fn scan(path: &str) -> Result<Vec<Tree>, String> {
    if !Path::new(path).is_dir() {
        return Err("仓库目录失联".into());
    }
    let mut trees = list(path)?;
    // A vanished nested repository must not silently become its parent repository.
    let root = Path::new(path).canonicalize().map_err(|_| "仓库不可用")?;
    if !trees
        .iter()
        .any(|tree| Path::new(&tree.path).canonicalize().as_ref().ok() == Some(&root))
    {
        return Err("目录已不是工作树根目录".into());
    }
    thread::scope(|scope| {
        let size = trees.len().div_ceil(4);
        for chunk in trees.chunks_mut(size) {
            scope.spawn(|| {
                for tree in chunk {
                    if let Err(error) = status(tree) {
                        tree.error = error;
                    }
                }
            });
        }
    });
    commits(path, &mut trees);
    Ok(trees)
}

pub fn branches(path: &str) -> Result<Vec<String>, String> {
    let refs = git(
        path,
        &[
            "for-each-ref",
            "--format=%(refname)",
            "refs/heads",
            "refs/remotes",
        ],
    )?;
    Ok(refs
        .lines()
        .map(|s| {
            s.strip_prefix("refs/heads/")
                .or_else(|| s.strip_prefix("refs/"))
                .unwrap_or(s)
                .into()
        })
        .collect())
}

pub fn fetch(path: &str) -> Result<bool, String> {
    if !Path::new(path).join(".git").exists() || git(path, &["rev-parse", "--show-prefix"])? != "\n"
    {
        return Err("本地仓库不可用".into());
    }
    if git(path, &["remote"])?.trim().is_empty() {
        return Ok(false);
    }
    run_git(
        path,
        &[
            "fetch",
            "--all",
            "--no-recurse-submodules",
            "--no-auto-maintenance",
        ],
        &[],
        true,
    )?;
    Ok(true)
}

pub const CLIENTS: &[&str] = &["SourceTree", "Fork", "Tower", "GitHub Desktop"];
pub const TERMINALS: &[&str] = &[
    "Rex",
    "iTerm2",
    "Ghostty",
    "Warp",
    "kitty",
    "WezTerm",
    "Alacritty",
    "Terminal",
];

// Accept persisted Swift bundle identifiers and Electron client identifiers.
pub fn app_name(app: &str) -> &str {
    match app {
        "sourcetree" | "Sourcetree" => "SourceTree",
        "fork" => "Fork",
        "tower" => "Tower",
        "github-desktop" => "GitHub Desktop",
        "com.superlogical.rex" => "Rex",
        "com.googlecode.iterm2" => "iTerm2",
        "com.mitchellh.ghostty" => "Ghostty",
        "dev.warp.Warp-Stable" => "Warp",
        "net.kovidgoyal.kitty" => "kitty",
        "com.github.wez.wezterm" => "WezTerm",
        "org.alacritty" => "Alacritty",
        "com.apple.Terminal" => "Terminal",
        other => other,
    }
}

fn app_path(app: &str) -> Option<PathBuf> {
    let path = Path::new(app);
    if path.is_absolute() {
        return (path.extension().is_some_and(|s| s == "app") && path.is_dir())
            .then(|| path.to_owned());
    }
    let app = app_name(app);
    if !CLIENTS.contains(&app) && !TERMINALS.contains(&app) {
        return None;
    }
    let names = match app {
        "SourceTree" => &["Sourcetree", "SourceTree"][..],
        "Tower" => &["Tower", "Tower 3", "Tower 2"],
        "iTerm2" => &["iTerm", "iTerm2"],
        _ => std::slice::from_ref(&app),
    };
    let roots = [
        PathBuf::from("/Applications"),
        std::env::home_dir()?.join("Applications"),
        PathBuf::from("/System/Applications/Utilities"),
    ];
    roots
        .iter()
        .flat_map(|root| {
            names
                .iter()
                .map(move |name| root.join(format!("{name}.app")))
        })
        .find(|p| p.is_dir())
}

pub fn installed(app: &str) -> bool {
    app_path(app).is_some()
}

fn client_cli(app: &str, bundle: &Path) -> Option<PathBuf> {
    let binary = match app {
        "Tower" => "gittower",
        "Fork" => "fork",
        "GitHub Desktop" => "github",
        _ => return None,
    };
    let home = std::env::home_dir()?;
    let roots = [
        bundle.join("Contents/Helpers"),
        home.join(".local/bin"),
        home.join("bin"),
        "/usr/local/bin".into(),
        "/opt/homebrew/bin".into(),
    ];
    let canonical = bundle.canonicalize().ok()?;
    roots
        .iter()
        .filter_map(|root| root.join(binary).canonicalize().ok())
        .find(|target| target.starts_with(&canonical) && target.is_file())
}

pub fn open(path: &str, app: &str) -> Result<(), String> {
    if !Path::new(path).is_absolute() || !Path::new(path).is_dir() {
        return Err("目录不可用，请刷新后重试".into());
    }
    let name = match app {
        "auto" => CLIENTS
            .iter()
            .copied()
            .find(|name| installed(name))
            .ok_or("没有可用的 Git 客户端")?,
        "terminal" => TERMINALS
            .iter()
            .copied()
            .find(|name| installed(name))
            .unwrap_or("Terminal"),
        other => app_name(other),
    };
    let mut command = Command::new("/usr/bin/open");
    match name {
        "Finder" | "finder" => {
            command.args(["-b", "com.apple.finder"]);
        }
        "SourceTree"
            if execute(
                Command::new("/usr/bin/open").args(["-b", "com.torusknot.SourceTreeNotMAS", path]),
                &[],
                5,
            )
            .is_ok() =>
        {
            return Ok(());
        }
        _ => {
            let bundle = app_path(name).ok_or("未找到所选应用，请检查安装位置")?;
            if let Some(bin) = client_cli(name, &bundle) {
                command = Command::new(bin);
            } else {
                command.arg("-a").arg(bundle);
            }
        }
    }
    execute(command.arg(path), &[], 5)
        .map(|_| ())
        .map_err(|_| "无法在所选应用中打开此目录".into())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn scan_linked_trees_and_fetch_without_moving_head() {
        let temp = tempfile::tempdir().unwrap();
        let init = |dir: &str| {
            let p = temp.path().join(dir);
            std::fs::create_dir(&p).unwrap();
            let path = p
                .canonicalize()
                .unwrap()
                .into_os_string()
                .into_string()
                .unwrap();
            git(&path, &["init", "-b", "main"]).unwrap();
            path
        };
        let repo = init("a b");
        let remote = init("remote");
        let file = Path::new(&repo).join("? source");
        std::fs::write(&file, b"before").unwrap();
        git(&repo, &["add", "."]).unwrap();
        git(
            &repo,
            &[
                "-c",
                "user.name=Test",
                "-c",
                "user.email=test@example.invalid",
                "-c",
                "commit.gpgsign=false",
                "commit",
                "-m",
                "seed",
            ],
        )
        .unwrap();
        let linked = temp.path().canonicalize().unwrap().join("line\nbreak");
        let linked = linked.to_str().unwrap();
        git(&repo, &["worktree", "add", "-b", "topic", linked]).unwrap();
        assert_eq!(resolve(linked).unwrap(), repo);
        git(&repo, &["mv", "? source", "renamed"]).unwrap();
        std::fs::write(Path::new(&repo).join("renamed"), b"after").unwrap();
        std::fs::write(Path::new(linked).join("untracked"), b"x").unwrap();
        let trees = scan(&repo).unwrap();
        assert_eq!(trees.len(), 2);
        assert_eq!(trees[0].subject, "seed");
        assert_eq!(
            (trees[0].staged, trees[0].unstaged, trees[0].untracked),
            (1, 1, 0)
        );
        assert_eq!(
            (&*trees[1].path, &*trees[1].branch, trees[1].untracked),
            (linked, "topic", 1)
        );
        assert!(!fetch(&repo).unwrap());
        git(
            &remote,
            &[
                "-c",
                "user.name=Test",
                "-c",
                "user.email=test@example.invalid",
                "-c",
                "commit.gpgsign=false",
                "commit",
                "--allow-empty",
                "-m",
                "remote seed",
            ],
        )
        .unwrap();
        git(&repo, &["remote", "add", "fixture", &remote]).unwrap();
        assert!(fetch(&repo).unwrap());
        assert_eq!(
            git(&repo, &["rev-parse", "HEAD"]).unwrap().trim(),
            trees[0].head
        );
        assert!(
            branches(&repo)
                .unwrap()
                .contains(&"remotes/fixture/main".to_string())
        );
        git(
            &repo,
            &["remote", "set-url", "fixture", &format!("{remote}/secret")],
        )
        .unwrap();
        assert!(!fetch(&repo).unwrap_err().contains("secret"));
    }
}
