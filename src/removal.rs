//! Worktree removal uses a local, single-use review. Never prune other entries,
//! force removal, delete a branch, or depend on remote publication.
use crate::backend::{git, git_input};
use std::{
    collections::BTreeSet,
    ffi::CString,
    fs::{self, Metadata, OpenOptions},
    io::{Error, ErrorKind, Read},
    os::{
        fd::AsRawFd,
        unix::{
            ffi::OsStrExt,
            fs::{DirBuilderExt, MetadataExt, OpenOptionsExt},
        },
    },
    path::{Path, PathBuf},
    sync::Mutex,
    time::{SystemTime, UNIX_EPOCH},
};

type Check<T> = Result<T, String>;
const UNAVAILABLE: &str = "工作树失联或已变化";
const CHANGED: &str = "内容有变化，未删除。请重新核对清单。";
const HISTORY: &str = "无法核验工作树的本地历史，未删除";
static REMOVAL: Mutex<()> = Mutex::new(());

#[derive(Clone, Debug, PartialEq)]
pub struct Review {
    pub ignored: Vec<String>,
    pub missing: bool,
    pub detached: bool,
    repo: String,
    primary: String,
    path: String,
    commit: String,
    branch: String,
    record: PathBuf,
    identity: (u64, u64),
    checkout: Option<(u64, u64)>,
    history: Option<History>,
    index: Stamp,
    stamps: Vec<Stamp>,
}

#[derive(Clone, Debug, PartialEq)]
struct History {
    log: Option<String>,
    previous: Option<String>,
    commits: BTreeSet<String>,
}
#[derive(Clone, Debug, PartialEq)]
struct Stamp {
    id: (u64, u64),
    mode: u32,
    size: u64,
    modified: (i64, i64),
}

fn require(ok: bool) -> Check<()> {
    ok.then_some(()).ok_or_else(|| UNAVAILABLE.to_owned())
}

fn identity(info: &Metadata) -> (u64, u64) {
    (info.dev(), info.ino())
}

fn stamp(path: &Path) -> Check<Stamp> {
    let info = path.symlink_metadata().map_err(|_| CHANGED)?;
    Ok(Stamp {
        id: identity(&info),
        mode: info.mode(),
        size: info.len(),
        modified: (info.mtime(), info.mtime_nsec()),
    })
}

fn directory(path: &Path) -> Check<(u64, u64)> {
    let meta = path.symlink_metadata().map_err(|_| UNAVAILABLE)?;
    require(meta.is_dir())?;
    Ok(identity(&meta))
}

fn absent(path: &Path) -> bool {
    path.symlink_metadata()
        .is_err_and(|e| e.kind() == ErrorKind::NotFound)
}

fn bounded(path: &Path, max: u64) -> Check<String> {
    let file = OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(path)
        .map_err(|_| UNAVAILABLE)?;
    let meta = file.metadata().map_err(|_| UNAVAILABLE)?;
    require(meta.is_file() && (1..=max).contains(&meta.len()))?;
    let mut s = String::new();
    file.take(max + 1)
        .read_to_string(&mut s)
        .map_err(|_| UNAVAILABLE)?;
    require(s.len() as u64 == meta.len())?;
    Ok(s)
}

fn oid(id: &str) -> bool {
    matches!(id.len(), 40 | 64)
        && id
            .bytes()
            .all(|c| c.is_ascii_hexdigit() && !c.is_ascii_uppercase())
}

fn line(s: &str) -> &str {
    s.strip_suffix('\n').unwrap_or(s)
}

fn history(dir: &Path, commit: &str, branch: &str) -> Check<History> {
    let detached = branch.is_empty();
    let head = bounded(&dir.join("HEAD"), 4096)?;
    require(if detached {
        line(&head) == commit
    } else {
        line(&head) == format!("ref: {branch}")
    })?;
    let logs = dir.join("logs");
    if !absent(&logs) {
        directory(&logs)?;
    }
    for p in [dir.join("refs"), logs.join("refs")] {
        if !absent(&p) {
            directory(&p)?;
            require(fs::read_dir(p).map_err(|_| HISTORY)?.next().is_none())?;
        }
    }
    let mut commits = BTreeSet::from([commit.to_owned()]);
    let mut last = None;
    let valid = |id: &str| oid(id) && id.len() == commit.len();
    let nonzero = |id: &str| id.bytes().any(|c| c != b'0');
    let log = if absent(&logs.join("HEAD")) {
        None
    } else {
        let text = bounded(&logs.join("HEAD"), 262144)?;
        require(text.ends_with('\n'))?;
        for entry in text.lines() {
            let (old, rest) = entry.split_once(' ').ok_or(HISTORY)?;
            let (new, _) = rest.split_once(' ').ok_or(HISTORY)?;
            require(valid(old) && valid(new) && nonzero(new))?;
            if nonzero(old) {
                commits.insert(old.to_owned());
            }
            commits.insert(new.to_owned());
            require(commits.len() <= 128)?;
            last = Some(new.to_owned());
        }
        Some(text)
    };
    require(!detached || last.as_deref() == Some(commit))?;
    let previous = if absent(&dir.join("ORIG_HEAD")) {
        None
    } else {
        let text = bounded(&dir.join("ORIG_HEAD"), 256)?;
        require(valid(line(&text)) && nonzero(line(&text)))?;
        commits.insert(line(&text).to_owned());
        Some(text)
    };
    Ok(History {
        log,
        previous,
        commits,
    })
}

fn review_status(path: &str) -> Check<(Vec<String>, Vec<Stamp>)> {
    let raw = git(
        path,
        &[
            "status",
            "--porcelain=v1",
            "-z",
            "--ignored=matching",
            "--untracked-files=all",
            "--ignore-submodules=none",
        ],
    )?;
    let mut entries = raw.split_terminator('\0');
    let mut items = Vec::new();
    let (mut tracked, mut untracked) = (0, 0);
    let mut dirty = Vec::new();
    while let Some(entry) = entries.next() {
        let name = entry
            .get(3..)
            .filter(|n| !n.is_empty() && entry.as_bytes()[2] == b' ')
            .ok_or(UNAVAILABLE)?;
        if entry.starts_with("!! ") {
            if items.len() >= 256 || name.len() > 1024 {
                return Err("本地项目太多，无法完整列出，未删除".into());
            }
            let relative = name.strip_suffix('/').unwrap_or(name);
            require(relative.split('/').all(|s| !matches!(s, "" | "." | "..")))?;
            items.push((name.to_owned(), stamp(&Path::new(path).join(relative))?));
        } else {
            if dirty.len() < 12 {
                dirty.push(name.chars().take(1024).collect::<String>());
            }
            if entry.starts_with("?? ") {
                untracked += 1;
            } else {
                tracked += 1;
                if entry.as_bytes()[..2]
                    .iter()
                    .any(|&c| matches!(c, b'R' | b'C'))
                {
                    entries.next().ok_or(UNAVAILABLE)?;
                }
            }
        }
    }
    if tracked + untracked > 0 {
        return Err(format!(
            "未删除：{tracked} 项改动，{untracked} 项未跟踪\n{}",
            dirty.join("\n")
        ));
    }
    items.sort_by(|a, b| a.0.cmp(&b.0));
    Ok(items.into_iter().unzip())
}

fn common(path: &str) -> Check<PathBuf> {
    let s = git(
        path,
        &["rev-parse", "--path-format=absolute", "--git-common-dir"],
    )?;
    fs::canonicalize(line(&s)).map_err(|_| UNAVAILABLE.into())
}

fn record_for(admin: &Path, path: &Path) -> Check<PathBuf> {
    directory(admin)?;
    let expected = path.join(".git");
    let mut found = None;
    for entry in fs::read_dir(admin).map_err(|_| UNAVAILABLE)? {
        let dir = entry.map_err(|_| UNAVAILABLE)?.path();
        directory(&dir)?;
        let target = bounded(&dir.join("gitdir"), 65536)?;
        let candidate = dir.join(line(&target));
        let mut actual = PathBuf::new();
        for component in candidate.components() {
            match component {
                std::path::Component::ParentDir => require(actual.pop())?,
                std::path::Component::CurDir => (),
                other => actual.push(other),
            }
        }
        if actual == expected {
            require(found.is_none())?;
            found = Some(dir);
        }
    }
    found.ok_or_else(|| UNAVAILABLE.to_owned())
}

fn ready(dir: &Path) -> bool {
    dir.join("index")
        .symlink_metadata()
        .is_ok_and(|m| m.is_file())
        && [
            "locked",
            "index.lock",
            "MERGE_HEAD",
            "REBASE_HEAD",
            "CHERRY_PICK_HEAD",
            "REVERT_HEAD",
            "BISECT_START",
            "rebase-merge",
            "rebase-apply",
            "sequencer",
        ]
        .iter()
        .all(|f| absent(&dir.join(f)))
}

pub fn inspect(repo: &str, path: &str, missing: bool) -> Check<Review> {
    let target = Path::new(path);
    require(
        Path::new(repo).is_absolute()
            && target.is_absolute()
            && !path
                .split('/')
                .skip(1)
                .any(|s| matches!(s, "" | "." | "..")),
    )?;
    let raw = git(repo, &["worktree", "list", "--porcelain", "-z"])?;
    let primary = raw
        .split('\0')
        .next()
        .and_then(|s| s.strip_prefix("worktree "))
        .ok_or(UNAVAILABLE)?;
    if primary == path {
        return Err("主工作树不可删除".into());
    }
    let mut matching = raw.split("\0\0").filter(|r| {
        r.split('\0')
            .next()
            .and_then(|s| s.strip_prefix("worktree "))
            == Some(path)
    });
    let fields = matching.next().ok_or(UNAVAILABLE)?;
    require(matching.next().is_none())?;
    let flag = |k: &str| fields.split('\0').any(|s| s.split(' ').next() == Some(k));
    if flag("locked") {
        return Err("工作树已锁定".into());
    }
    require(missing == flag("prunable"))?;
    let detached = flag("detached");
    let commit = fields
        .split('\0')
        .find_map(|s| s.strip_prefix("HEAD "))
        .ok_or(UNAVAILABLE)?;
    let branch = fields
        .split('\0')
        .find_map(|s| s.strip_prefix("branch "))
        .unwrap_or("");
    require(
        oid(commit)
            && if detached {
                branch.is_empty()
            } else {
                branch.starts_with("refs/heads/")
            },
    )?;
    let root = common(primary)?;
    require(common(repo)? == root)?;
    let record = record_for(&root.join("worktrees"), target)?;
    let identity = directory(&record)?;
    require(ready(&record))?;
    let index = stamp(&record.join("index"))?;
    let admin = format!("--git-dir={}", record.to_str().ok_or(UNAVAILABLE)?);
    let cwd = format!("--work-tree={primary}");
    let resolved = git(primary, &[&admin, &cwd, "rev-parse", "--verify", "HEAD"])?;
    let origin = git(
        primary,
        &[
            &admin,
            &cwd,
            "rev-parse",
            "--path-format=absolute",
            "--git-common-dir",
        ],
    )?;
    require(
        line(&resolved) == commit && fs::canonicalize(line(&origin)).ok().as_ref() == Some(&root),
    )?;
    if !detached {
        require(
            line(&git(
                primary,
                &[&admin, &cwd, "symbolic-ref", "--quiet", "HEAD"],
            )?) == branch,
        )?;
    }
    let (ignored, stamps, checkout) = if missing {
        prove_absent(target)?;
        let staged = git(
            primary,
            &[
                &admin,
                &cwd,
                "diff",
                "--cached",
                "--name-only",
                "-z",
                "--no-ext-diff",
                "--ignore-submodules=none",
                commit,
                "--",
            ],
        )?;
        if !staged.is_empty() {
            return Err("失联工作树仍有暂存改动，未删除".into());
        }
        (vec![], vec![], None)
    } else {
        let id = directory(target)?;
        let top = git(path, &["rev-parse", "--show-toplevel"])?;
        let actual = git(path, &["rev-parse", "--absolute-git-dir"])?;
        require(line(&top) == path && common(path)? == root && Path::new(line(&actual)) == record)?;
        let (ignored, stamps) = review_status(path)?;
        (ignored, stamps, Some(id))
    };
    let history = if missing || detached {
        let h = history(&record, commit, branch).map_err(|_| HISTORY)?;
        let ids = h
            .commits
            .iter()
            .map(|id| format!("{id}\n"))
            .collect::<String>();
        let expected = h
            .commits
            .iter()
            .map(|id| format!("{id} commit\n"))
            .collect::<String>();
        if git_input(
            primary,
            &["cat-file", "--batch-check=%(objectname) %(objecttype)"],
            ids.as_bytes(),
        )? != expected
        {
            return Err(HISTORY.into());
        }
        Some(h)
    } else {
        None
    };
    Ok(Review {
        repo: repo.into(),
        primary: primary.into(),
        path: path.into(),
        commit: commit.into(),
        branch: branch.into(),
        ignored,
        missing,
        detached,
        identity,
        index,
        record,
        checkout,
        history,
        stamps,
    })
}

// A missing mount, unreadable ancestor or dangling link isn't proof that a checkout is gone.
fn prove_absent(path: &Path) -> Check<()> {
    require(
        !["/Volumes", "/Network", "/net", "/automount"]
            .iter()
            .any(|x| path.starts_with(x)),
    )?;
    for candidate in path.ancestors() {
        let parent = candidate
            .parent()
            .filter(|p| p.parent().is_some())
            .ok_or(UNAVAILABLE)?;
        if absent(parent) {
            continue;
        }
        let id = directory(parent)?;
        require(parent.canonicalize().map_err(|_| UNAVAILABLE)?.as_os_str() == parent.as_os_str())?;
        let file = OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_DIRECTORY | libc::O_NOFOLLOW)
            .open(parent)
            .map_err(|_| UNAVAILABLE)?;
        // Limit metadata-only cleanup to the local startup data volume.
        require(
            identity(&file.metadata().map_err(|_| UNAVAILABLE)?) == id
                && id.0 == fs::metadata("/private/var").map_err(|_| UNAVAILABLE)?.dev(),
        )?;
        let name = CString::new(candidate.file_name().ok_or(UNAVAILABLE)?.as_bytes())
            .map_err(|_| UNAVAILABLE)?;
        let mut stat = std::mem::MaybeUninit::<libc::stat>::uninit();
        // SAFETY: fd is an open directory, name is NUL-terminated, and stat points to writable storage.
        let result = unsafe {
            libc::fstatat(
                file.as_raw_fd(),
                name.as_ptr(),
                stat.as_mut_ptr(),
                libc::AT_SYMLINK_NOFOLLOW,
            )
        };
        return require(result == -1 && Error::last_os_error().kind() == ErrorKind::NotFound);
    }
    Err(UNAVAILABLE.into())
}

fn move_exclusive(from: &Path, to: &Path) -> Check<()> {
    let from = CString::new(from.as_os_str().as_bytes()).map_err(|_| UNAVAILABLE)?;
    let to = CString::new(to.as_os_str().as_bytes()).map_err(|_| UNAVAILABLE)?;
    // SAFETY: both C strings remain alive through the call. Never replace a revived registration.
    require(unsafe { libc::renamex_np(from.as_ptr(), to.as_ptr(), libc::RENAME_EXCL) } == 0)
}

fn unique() -> String {
    format!(
        "{}-{}",
        std::process::id(),
        SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_nanos()
    )
}

fn forget_stale(r: &Review) -> Check<()> {
    // Move one administrative record, never the checkout, out of Git's namespace.
    let root = r
        .record
        .parent()
        .and_then(Path::parent)
        .ok_or(UNAVAILABLE)?;
    let checkpoint = root.join(format!("gitboard-stale-{}", unique()));
    let saved = checkpoint.join(r.record.file_name().ok_or(UNAVAILABLE)?);
    fs::DirBuilder::new()
        .mode(0o700)
        .create(&checkpoint)
        .map_err(|_| UNAVAILABLE)?;
    let target = Path::new(&r.path);
    let isolate = || {
        prove_absent(target)?;
        require(directory(&r.record)? == r.identity)?;
        move_exclusive(&r.record, &saved)
    };
    if let Err(e) = isolate() {
        let _ = fs::remove_dir(&checkpoint);
        return Err(e);
    }
    if directory(&saved) != Ok(r.identity)
        || !ready(&saved)
        || stamp(&saved.join("index")).as_ref().ok() != Some(&r.index)
        || history(&saved, &r.commit, &r.branch).as_ref().ok() != r.history.as_ref()
        || prove_absent(target).is_err()
    {
        move_exclusive(&saved, &r.record)
            .map_err(|_| format!("登记未自动恢复，已保留恢复备份 {}", saved.display()))?;
        let _ = fs::remove_dir(&checkpoint);
        return Err(CHANGED.into());
    }
    fs::remove_dir_all(&saved)
        .and_then(|()| fs::remove_dir(&checkpoint))
        .map_err(|_| {
            format!(
                "失联登记已移除，但元数据清理未完成 {}",
                checkpoint.display()
            )
        })
}

pub fn remove(review: Review) -> Check<()> {
    let _guard = REMOVAL.lock().map_err(|_| UNAVAILABLE)?;
    let recheck = || {
        if inspect(&review.repo, &review.path, review.missing)? != review {
            return Err(CHANGED.to_string());
        }
        Ok(())
    };
    recheck()?;
    if let Some(h) = &review.history {
        let prefix = format!("refs/gitboard/recovery/{}", unique());
        let mut commands = String::from("start\n");
        for id in &h.commits {
            commands.push_str(&format!("create {prefix}/{id} {id}\n"));
        }
        commands.push_str("prepare\ncommit\n");
        git_input(
            &review.primary,
            &["update-ref", "--stdin"],
            commands.as_bytes(),
        )
        .map_err(|_| "无法保留工作树的本地提交，未删除")?;
    }
    recheck()?;
    if review.missing {
        return forget_stale(&review);
    }
    git(&review.primary, &["worktree", "remove", "--", &review.path])
        .map(|_| ())
        .map_err(|_| "Git 拒绝删除或超时，请刷新后核对".into())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reviewed_removal_is_scoped_and_preserves_history() {
        let base = tempfile::tempdir().unwrap();
        let dir = base.path().canonicalize().unwrap();
        let repo = dir.to_str().unwrap();
        let regular = dir.join("review");
        let path = regular.to_str().unwrap();
        let run = |args: &[&str]| git(repo, args).unwrap();
        run(&["init", "-b", "main"]);
        run(&[
            "-c",
            "user.name=Test",
            "-c",
            "user.email=test@example.invalid",
            "-c",
            "commit.gpgsign=false",
            "commit",
            "--allow-empty",
            "-m",
            "seed",
        ]);
        run(&["worktree", "add", "-b", "review", path]);
        assert!(inspect(repo, repo, false).is_err());
        fs::write(dir.join(".git/info/exclude"), "/cache\n/shared\n").unwrap();
        let shared = dir.join("keep");
        fs::write(&shared, "keep").unwrap();
        std::os::unix::fs::symlink(&shared, regular.join("shared")).unwrap();
        let before = inspect(repo, path, false).unwrap();
        assert_eq!(before.ignored, ["shared"]);
        fs::write(regular.join("cache"), "ignored").unwrap();
        assert_eq!(remove(before).unwrap_err(), CHANGED);
        let revised = inspect(repo, path, false).unwrap();
        fs::write(regular.join("draft"), "mine").unwrap();
        assert!(remove(revised).unwrap_err().contains("draft"));
        fs::remove_file(regular.join("draft")).unwrap();
        remove(inspect(repo, path, false).unwrap()).unwrap();
        assert!(!regular.exists() && shared.exists());
        run(&["rev-parse", "--verify", "refs/heads/review"]);
        run(&["worktree", "add", "--detach", path]);
        run(&["worktree", "lock", path]);
        assert!(inspect(repo, path, false).unwrap_err().contains("锁定"));
        run(&["worktree", "unlock", path]);
        git(
            path,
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
                "private",
            ],
        )
        .unwrap();
        let private = git(path, &["rev-parse", "HEAD"]).unwrap();
        remove(inspect(repo, path, false).unwrap()).unwrap();
        assert!(run(&["for-each-ref", "refs/gitboard/recovery"]).contains(line(&private)));
        run(&["worktree", "add", "--detach", path]);
        let stale = dir.join("other");
        run(&["worktree", "add", "--detach", stale.to_str().unwrap()]);
        fs::write(stale.join("staged"), "keep stage").unwrap();
        git(stale.to_str().unwrap(), &["add", "-f", "staged"]).unwrap();
        fs::remove_dir_all(&stale).unwrap();
        assert!(
            inspect(repo, stale.to_str().unwrap(), true)
                .unwrap_err()
                .contains("暂存")
        );
        fs::remove_dir_all(regular.clone()).unwrap();
        let prior = inspect(repo, path, true).unwrap();
        fs::create_dir(&regular).unwrap();
        fs::write(regular.join("back"), "revived").unwrap();
        assert!(remove(prior).is_err());
        assert!(regular.join("back").exists());
        fs::remove_dir_all(&regular).unwrap();
        let plan = inspect(repo, path, true).unwrap();
        remove(plan).unwrap();
        let list = run(&["worktree", "list", "--porcelain"]);
        assert!(!list.contains(path) && list.contains("other"));
        assert!(
            run(&["for-each-ref", "refs/gitboard/recovery"]).contains("refs/gitboard/recovery")
        );
    }
}
