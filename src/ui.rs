use super::*;
use backend::Tree;
use gpui_component::{input::Input, tooltip::Tooltip};
use snapshot::{FILTERS, stamp};
#[derive(Clone, Copy)]
struct Palette {
    bg: u32,
    card: u32,
    line: u32,
    ink: u32,
    muted: u32,
    hover: u32,
    selected: u32,
    blue: u32,
    red: u32,
    green: u32,
    amber: u32,
}
impl Palette {
    fn new(dark: bool) -> Self {
        if dark {
            Self {
                bg: 0x14171d,
                card: 0x1d212a,
                line: 0x303643,
                ink: 0xe9edf6,
                muted: 0x9da9be,
                hover: 0x282e39,
                selected: 0x29384f,
                blue: 0x80b4ff,
                red: 0xff8580,
                green: 0x61d6b2,
                amber: 0xffad6d,
            }
        } else {
            Self {
                bg: 0xf0f3f8,
                card: 0xffffff,
                line: 0xdfe5ee,
                ink: 0x17243b,
                muted: 0x60728b,
                hover: 0xf3f6fb,
                selected: 0xe5efff,
                blue: 0x2864d9,
                red: 0xc53645,
                green: 0x07866c,
                amber: 0xbc560d,
            }
        }
    }
    fn tone(&self, i: usize) -> u32 {
        match i {
            1 | 3 => self.amber,
            2 => self.red,
            4 | 0 => self.blue,
            5 => self.green,
            _ => self.muted,
        }
    }
}
fn h() -> Div {
    div().flex().items_center()
}
fn v() -> Div {
    div().flex().flex_col()
}
fn bold() -> Div {
    div().font_weight(FontWeight::SEMIBOLD)
}
fn ico(name: &'static str, color: u32) -> Svg {
    svg()
        .path(format!("icons/{name}.svg"))
        .size(px(15.))
        .text_color(rgb(color))
        .flex_shrink_0()
}
fn muted(t: impl Into<SharedString>, c: Palette) -> Div {
    div()
        .text_color(rgb(c.muted))
        .text_size(px(12.))
        .child(t.into())
}
fn tag(t: String, color: u32) -> Div {
    bold()
        .px_2()
        .py_0p5()
        .text_size(px(11.))
        .bg(rgba(color << 8 | 23))
        .text_color(rgb(color))
        .rounded_md()
        .child(t)
}
fn btn(
    cx: &mut Cx,
    c: Palette,
    id: impl Into<SharedString>,
    label: impl Into<SharedString>,
    icon: &'static str,
    act: impl Fn(&mut Workbench, &mut Window, &mut Cx) + 'static,
) -> Stateful<Div> {
    let text = label.into();
    let id = id.into();
    let hint = id.clone();
    h().id(id)
        .flex_shrink_0()
        .cursor_pointer()
        .rounded_md()
        .gap_1p5()
        .px_1p5()
        .h(px(28.))
        .text_color(rgb(c.muted))
        .when(!icon.is_empty(), |d| d.child(ico(icon, c.muted)))
        .when(!text.is_empty(), |d| {
            d.child(text.clone()).text_color(rgb(c.ink))
        })
        .hover(move |d| d.bg(rgba(c.blue << 8 | 26)).text_color(rgb(c.blue)))
        .tooltip(move |w, cx| Tooltip::new(hint.clone()).build(w, cx))
        .on_click(cx.listener(move |s: &mut Workbench, _, w, cx| {
            cx.stop_propagation();
            s.focus.focus(w);
            act(s, w, cx);
            cx.notify()
        }))
}
fn command(
    cx: &mut Cx,
    c: Palette,
    text: &'static str,
    act: impl Fn(&mut Workbench, &mut Window, &mut Cx) + 'static,
) -> Stateful<Div> {
    btn(cx, c, text, text, "", act)
        .border_1()
        .border_color(rgb(c.line))
        .px_3()
        .h(px(32.))
        .bg(rgb(c.card))
}
#[derive(Clone)]
struct Drag(Vec<Id>, String);
impl Render for Drag {
    fn render(&mut self, _: &mut Window, _: &mut Context<Self>) -> impl IntoElement {
        div()
            .p_2()
            .rounded_md()
            .bg(rgb(0x285fd4))
            .text_color(white())
            .child(self.1.clone())
    }
}
enum Line {
    Group(Id, String, Vec<Id>, bool),
    Entry(Row),
    Fold(Id, usize),
}
impl Workbench {
    fn filtered(&self) -> bool {
        self.filter != 0 || !self.query.is_empty()
    }
    pub(super) fn change_filter(&mut self, f: usize, q: String) {
        let was = self.filtered();
        if !was {
            self.prior = self.scroll.offset()
        }
        self.query = q;
        self.filter = f;
        self.hidden.clear();
        self.collapsed.clear();
        self.current = None;
        self.selected.clear();
        self.scroll.set_offset(if self.filtered() {
            Default::default()
        } else {
            self.prior
        });
    }
    fn matches(&self, k: &str, g: &str) -> bool {
        let r = &self.board.repos[k];
        let s = &self.data[k];
        let yes = |t: &str| t.to_lowercase().contains(&self.query);
        s.flags(r.fetched)[self.filter]
            && (self.query.is_empty()
                || yes(g)
                || yes(r.label())
                || yes(&r.name)
                || yes(&r.path)
                || s.trees.iter().any(|t| yes(&t.branch) || yes(&t.path))
                || s.branches.iter().any(|b| yes(b)))
    }
    fn expanded(&self, k: &str) -> bool {
        if !self.query.is_empty()
            && self.data[k].trees.iter().skip(1).any(|t| {
                format!("{} {}", t.branch, t.path)
                    .to_lowercase()
                    .contains(&self.query)
            })
        {
            !self.hidden.contains(k)
        } else {
            self.board.expanded.contains(k)
        }
    }
    fn expand(&mut self, k: &str) {
        if !self.query.is_empty()
            && self.data[k].trees.iter().skip(1).any(|t| {
                format!("{} {}", t.branch, t.path)
                    .to_lowercase()
                    .contains(&self.query)
            })
        {
            toggle(&mut self.hidden, k)
        } else {
            toggle(&mut self.board.expanded, k);
            self.save()
        }
    }
    fn lines(&self) -> Vec<Line> {
        let mut out = vec![];
        if self.by_status {
            let ordered = self.board.ordered();
            for (i, label) in FILTERS.iter().enumerate().skip(2) {
                let ids: Vec<_> = ordered
                    .iter()
                    .filter(|k| self.data[*k].rank(self.board.repos[*k].fetched) == i)
                    .cloned()
                    .collect();
                if !ids.is_empty() {
                    self.append_group(&mut out, &format!("status{i}"), label, &ids);
                }
            }
        } else {
            for k in &self.board.root {
                if let Some(g) = self.board.groups.get(k) {
                    self.append_group(&mut out, k, &g.name, &g.items);
                } else if self.matches(k, "未分组") {
                    // Top-level repositories stay visible even with old collapsed-section preferences.
                    self.append_repo(&mut out, k.clone());
                }
            }
        }
        out
    }
    fn append_group(&self, out: &mut Vec<Line>, id: &str, name: &str, items: &[Id]) {
        let ids: Vec<_> = items
            .iter()
            .filter(|k| self.matches(k, name))
            .cloned()
            .collect();
        if self.filtered() && ids.is_empty() {
            return;
        }
        let closed = if self.filtered() || self.by_status {
            &self.collapsed
        } else {
            &self.board.closed
        };
        let open = !closed.contains(id);
        out.push(Line::Group(id.into(), name.into(), ids.clone(), open));
        if open {
            for k in ids {
                self.append_repo(out, k);
            }
        }
    }
    fn append_repo(&self, out: &mut Vec<Line>, k: Id) {
        out.push(Line::Entry(Row(k.clone(), None)));
        let trees = &self.data[&k].trees;
        if trees.len() < 2 || !self.expanded(&k) {
            return;
        }
        let mut extra = vec![];
        let mut rows = vec![];
        for (i, t) in trees.iter().enumerate() {
            let row = Line::Entry(Row(k.clone(), Some(t.path.clone())));
            if i > 0
                && t.clean()
                && (self.query.is_empty()
                    || !format!("{} {}", t.path, t.branch)
                        .to_lowercase()
                        .contains(&self.query))
            {
                extra.push(row)
            } else {
                rows.push((
                    if i == 0 {
                        0
                    } else if t.bad() {
                        1
                    } else {
                        2
                    },
                    row,
                ))
            }
        }
        rows.sort_by_key(|v| v.0);
        out.extend(rows.into_iter().map(|v| v.1));
        if !extra.is_empty() {
            out.push(Line::Fold(k.clone(), extra.len()));
            if self.quiet.contains(&k) {
                out.extend(extra)
            }
        }
    }
    fn select(&mut self, row: Row, cmd: bool, shift: bool) {
        if shift && let Some(prev) = &self.current {
            let order: Vec<_> = self
                .lines()
                .into_iter()
                .filter_map(|v| match v {
                    Line::Entry(Row(id, None)) => Some(id),
                    _ => None,
                })
                .collect();
            if let (Some(i), Some(j)) = (
                order.iter().position(|k| k == &prev.0),
                order.iter().position(|k| k == &row.0),
            ) {
                self.selected = order[i.min(j)..=i.max(j)].to_vec()
            }
        } else if cmd {
            if self.selected.contains(&row.0) {
                self.selected.retain(|k| *k != row.0)
            } else {
                self.selected.push(row.0.clone())
            }
        } else {
            self.selected = vec![row.0.clone()]
        }
        self.current = Some(row)
    }
    pub(super) fn navigate(&mut self, delta: isize, shift: bool) {
        let entries: Vec<_> = self
            .lines()
            .into_iter()
            .enumerate()
            .filter_map(|(i, line)| {
                if let Line::Entry(r) = line {
                    Some((i, r))
                } else {
                    None
                }
            })
            .collect();
        let next = entries
            .iter()
            .position(|(_, r)| Some(r) == self.current.as_ref())
            .map(|i| i.saturating_add_signed(delta))
            .unwrap_or(0);
        if let Some((index, r)) = entries.get(next) {
            self.select(r.clone(), false, shift);
            self.scroll.scroll_to_item(*index);
            if matches!(self.panel, Panel::Details(_)) {
                self.panel = Panel::Details(r.clone())
            }
        }
    }
    fn tree(&self, row: &Row) -> Option<&Tree> {
        self.data
            .get(&row.0)?
            .trees
            .iter()
            .find(|t| row.1.as_ref().is_none_or(|v| v == &t.path))
    }
    fn copy(&mut self, text: String, cx: &mut Cx) {
        cx.write_to_clipboard(ClipboardItem::new_string(text));
        self.notice = "已复制到剪贴板".into()
    }
    fn key(&mut self, e: &KeyDownEvent, w: &mut Window, cx: &mut Cx) {
        let key = e.keystroke.key.as_str();
        let m = e.keystroke.modifiers;
        if key == "escape" {
            if !matches!(self.panel, Panel::Closed) {
                self.panel = Panel::Closed
            } else {
                self.search.update(cx, |i, cx| i.set_value("", w, cx));
                self.change_filter(0, String::new())
            }
            self.focus.focus(w);
            cx.notify();
            return;
        }
        if !matches!(self.panel, Panel::Closed | Panel::Details(_)) {
            return;
        }
        if m.platform && key == "f" && !m.shift {
            self.panel = Panel::Closed;
            self.search.update(cx, |i, cx| i.focus(w, cx));
            return;
        }
        if self.search.focus_handle(cx).is_focused(w) {
            if key == "down" {
                self.focus.focus(w);
                self.navigate(1, false);
                cx.notify()
            }
            return;
        }
        match key {
            "r" if m.platform => self.refresh(self.board.ordered()),
            "o" if m.platform => self.pick(false, cx),
            "up" | "down" | "tab" => self.navigate(
                if key == "up" || key == "tab" && m.shift {
                    -1
                } else {
                    1
                },
                m.shift && key != "tab",
            ),
            _ => {
                if let Some(r) = self.current.clone() {
                    match key {
                        "f" if m.platform && m.shift => self.panel = Panel::Confirm(vec![r.0]),
                        "c" if m.platform => {
                            if let Some(t) = self.tree(&r) {
                                self.copy(t.branch.clone(), cx)
                            }
                        }
                        "left" if r.1.is_some() => self.current = Some(Row(r.0, None)),
                        "right" if self.expanded(&r.0) => self.navigate(1, false),
                        "right" | "left" if self.expanded(&r.0) == (key == "left") => {
                            self.expand(&r.0)
                        }
                        "space" | "enter" | "i" if key != "i" || m.alt && m.platform => {
                            self.panel = if matches!(self.panel, Panel::Details(_)) {
                                Panel::Closed
                            } else {
                                Panel::Details(r)
                            }
                        }
                        _ => return,
                    }
                } else {
                    return;
                }
            }
        }
        cx.notify();
        cx.stop_propagation()
    }
    fn handle(&self, k: &str, label: &str, c: Palette) -> AnyElement {
        if self.filtered() || self.by_status {
            return div().w_3().into_any_element();
        }
        let keys = if self.selected.contains(&k.to_string()) {
            self.selected.clone()
        } else {
            vec![k.to_string()]
        };
        let text = if keys.len() > 1 {
            format!("移动 {} 个仓库", keys.len())
        } else {
            label.into()
        };
        muted("⠿", c)
            .id("grip")
            .cursor_move()
            .on_drag(Drag(keys, text), |item, _, _, cx| cx.new(|_| item.clone()))
            .into_any_element()
    }
    fn drop_area(&self, d: Stateful<Div>, k: &str, c: Palette, cx: &mut Cx) -> Stateful<Div> {
        if self.by_status || self.filtered() {
            return d;
        }
        let id = k.to_string();
        let id2 = id.clone();
        let group = self.board.groups.contains_key(k);
        let zone = self
            .target
            .as_ref()
            .filter(|(t, _)| t == k)
            .map(|t| t.1)
            .unwrap_or(1);
        d.drag_over::<Drag>(move |d, _, _, _| match zone {
            -1 => d.border_t_2().border_color(rgb(c.blue)),
            0 => d.bg(rgb(c.selected)),
            _ => d.border_b_2().border_color(rgb(c.blue)),
        })
        .on_drag_move(
            cx.listener(move |s: &mut Self, e: &DragMoveEvent<Drag>, _, cx| {
                let p = e.event.position;
                if !e.bounds.contains(&p) {
                    return;
                }
                let y = (p.y - e.bounds.origin.y) / e.bounds.size.height;
                let z = if group
                    && y > 0.24
                    && y < 0.76
                    && !e
                        .drag(cx)
                        .0
                        .iter()
                        .any(|key| s.board.groups.contains_key(key))
                {
                    0
                } else if y < 0.5 {
                    -1
                } else {
                    1
                };
                if s.target.as_ref() != Some(&(id.clone(), z)) {
                    s.target = Some((id.clone(), z));
                    cx.notify()
                }
            }),
        )
        .on_drop(cx.listener(move |s: &mut Self, d: &Drag, _, cx| {
            let zone = s
                .target
                .take()
                .filter(|(k, _)| k == &id2)
                .map(|t| t.1)
                .unwrap_or(1);
            s.board.move_to(&d.0, &id2, zone);
            s.selected.clear();
            s.save();
            cx.notify()
        }))
    }
}
impl Workbench {
    fn entry(&self, row: Row, c: Palette, cx: &mut Cx) -> AnyElement {
        let k = row.0.clone();
        let repo = &self.board.repos[&k];
        let s = &self.data[&k];
        let child = row.1.is_some();
        let main = child && row.1.as_ref() == s.trees.first().map(|t| &t.path);
        let selected = self.current.as_ref() == Some(&row) || !child && self.selected.contains(&k);
        let t = self.tree(&row);
        let path = row.1.clone().unwrap_or_else(|| repo.path.clone());
        let name = if main {
            "主工作树".into()
        } else if child {
            basename(&path)
        } else {
            repo.label().into()
        };
        let mut line = h()
            .id(SharedString::from(format!("row:{row:?}")))
            .w_full()
            .gap_2()
            .h(px(if child { 50. } else { 60. }))
            .px_3()
            .flex_shrink_0()
            .bg(rgb(if selected {
                c.selected
            } else if child {
                c.hover
            } else {
                c.card
            }))
            .border_b_1()
            .border_color(rgb(c.line))
            .hover(move |d| d.bg(rgb(if selected { c.selected } else { c.hover })));
        if child {
            line = line.pl(px(46.)).child(muted("└", c))
        } else {
            let key = k.clone();
            line = line
                .child(self.handle(&k, &name, c))
                .child(if s.trees.len() > 1 {
                    btn(
                        cx,
                        c,
                        "展开或收起工作树",
                        "",
                        if self.expanded(&k) {
                            "chevron-down"
                        } else {
                            "chevron-right"
                        },
                        move |s, _, _| s.expand(&key),
                    )
                    .into_any_element()
                } else {
                    div().w(px(27.)).into_any_element()
                });
        }
        let rank = if !child {
            s.rank(repo.fetched)
        } else if let Some(t) = t {
            if t.bad() {
                2
            } else if t.changes() > 0 {
                3
            } else if t.ahead + t.behind > 0 {
                4
            } else if t.clean() && repo.fetched > 0 {
                5
            } else {
                6
            }
        } else {
            6
        };
        let color = c.tone(rank);
        let mut head = h()
            .gap_2()
            .min_w_0()
            .child(
                div()
                    .rounded_full()
                    .size(px(7.))
                    .bg(rgb(color))
                    .flex_shrink_0(),
            )
            .child(bold().truncate().child(name));
        if !child && s.trees.len() > 1 {
            let key = k.clone();
            head = head.child(
                btn(
                    cx,
                    c,
                    "工作树数量",
                    format!("{} 树", s.trees.len()),
                    "",
                    move |s, _, _| s.expand(&key),
                )
                .text_size(px(11.))
                .h(px(20.))
                .bg(rgb(c.bg)),
            )
        }
        if !child {
            let kind = if repo.kind.is_empty() {
                s.kind
            } else {
                &repo.kind
            };
            if let Some((_, name)) = snapshot::KINDS
                .iter()
                .find(|(id, _)| *id == kind && !id.is_empty() && *id != "generic")
            {
                head = head.child(muted(*name, c))
            }
        }
        if !child && !repo.alias.is_empty() {
            head = head.child(muted(repo.name.clone(), c).truncate())
        }
        let branch = t.map(|t| t.branch.clone()).unwrap_or_default();
        let mut desc = h().gap_3().min_w_0();
        if !branch.is_empty() {
            let b = branch.clone();
            desc = desc.child(
                h().id("branch")
                    .cursor_pointer()
                    .max_w(relative(0.5))
                    .gap_1()
                    .text_size(px(12.))
                    .font_family("Menlo")
                    .text_color(rgb(c.blue))
                    .child(div().truncate().child(branch.clone()))
                    .child(ico("copy", c.muted).size(px(12.)))
                    .tooltip(move |w, cx| Tooltip::new(format!("复制 {branch}")).build(w, cx))
                    .on_click(cx.listener(move |s: &mut Self, _, _, cx| {
                        cx.stop_propagation();
                        s.copy(b.clone(), cx);
                        cx.notify()
                    })),
            );
        }
        if let Some(t) = t {
            desc = desc.child(muted(t.subject.clone(), c).truncate().flex_1())
        }
        let status = if !s.error.is_empty() {
            if s.checked > 0 {
                format!("已过期 · {}", s.error)
            } else {
                s.error.clone()
            }
        } else if let Some(t) = t {
            t.status(repo.fetched)
        } else {
            "检查中…".into()
        };
        let mut badges = h().gap_1().overflow_hidden();
        if !child {
            let others = &s.trees.get(1..).unwrap_or_default();
            for (label, n, index) in [
                ("他树异常", others.iter().filter(|t| t.bad()).count(), 2),
                (
                    "他树改动",
                    others.iter().filter(|t| t.changes() > 0).count(),
                    3,
                ),
                (
                    "他树差异",
                    others.iter().filter(|t| t.ahead + t.behind > 0).count(),
                    4,
                ),
            ] {
                if n > 0 {
                    badges = badges.child(tag(format!("{label} {n}"), c.tone(index)))
                }
            }
        }
        let mut right = v()
            .items_end()
            .overflow_hidden()
            .gap_0p5()
            .max_w(relative(0.41))
            .child(badges.child(tag(status, color).truncate()));
        if let Some(t) = t {
            right = right.child(muted(stamp(t.date), c))
        }
        line = line
            .child(v().flex_1().min_w_0().gap_0p5().child(head).child(desc))
            .child(right);
        let p1 = path.clone();
        let p2 = path.clone();
        let p3 = path.clone();
        let row1 = row.clone();
        let row2 = row.clone();
        line = line
            .child(
                h().gap_0p5()
                    .child(btn(
                        cx,
                        c,
                        "打开 Git 客户端",
                        "",
                        "external-link",
                        move |s, _, _| s.launch(p1.clone(), s.board.client.clone()),
                    ))
                    .child(btn(
                        cx,
                        c,
                        "在终端打开",
                        "",
                        "square-terminal",
                        move |s, _, _| s.launch(p2.clone(), s.terminal()),
                    ))
                    .child(btn(
                        cx,
                        c,
                        "在 Finder 中显示",
                        "",
                        "folder-open",
                        move |s, _, _| s.launch(p3.clone(), "Finder".into()),
                    ))
                    .child(btn(cx, c, "查看详情", "", "info", move |s, _, _| {
                        s.select(row1.clone(), false, false);
                        s.panel = Panel::Details(row1.clone())
                    })),
            )
            .on_click(cx.listener(move |s: &mut Self, e: &ClickEvent, w, cx| {
                s.focus.focus(w);
                s.select(row2.clone(), e.modifiers().platform, e.modifiers().shift);
                if e.click_count() == 2 {
                    s.launch(path.clone(), s.board.client.clone())
                } else if matches!(s.panel, Panel::Details(_)) {
                    s.panel = Panel::Details(row2.clone())
                }
                cx.notify()
            }));
        if !child {
            let key = k.clone();
            let id = k.clone();
            line = line
                .child(btn(
                    cx,
                    c,
                    "复制仓库工作树概况给 AI",
                    "",
                    "bot",
                    move |s, _, cx| {
                        s.copy(
                            snapshot::overview(&s.board, &s.data, std::slice::from_ref(&key), ""),
                            cx,
                        )
                    },
                ))
                .on_mouse_down(
                    MouseButton::Right,
                    cx.listener(move |s: &mut Self, _, _, cx| {
                        s.panel = Panel::Details(Row(id.clone(), None));
                        cx.notify()
                    }),
                );
            line = self.drop_area(line, &k, c, cx)
        } else if !main && let Some(t) = t {
            let path = t.path.clone();
            let missing = t.missing;
            if let Some(reason) = t.blocked(false) {
                line = line.child(muted(reason, c))
            } else if s.error.is_empty() {
                line = line.child(
                    btn(
                        cx,
                        c,
                        "重新核验附属工作树",
                        "删除…",
                        "",
                        move |s, _, _| s.review(k.clone(), path.clone(), missing),
                    )
                    .text_color(rgb(c.red)),
                )
            }
        }
        line.into_any_element()
    }
    fn group_line(
        &self,
        id: Id,
        name: String,
        ids: Vec<Id>,
        open: bool,
        c: Palette,
        cx: &mut Cx,
    ) -> AnyElement {
        let id1 = id.clone();
        let id2 = id.clone();
        let title = name.clone();
        let keys = self
            .board
            .groups
            .get(&id)
            .map(|g| g.items.clone())
            .unwrap_or_else(|| ids.clone());
        let mut bar = h()
            .id(SharedString::from(id.clone()))
            .gap_2()
            .px_2()
            .h(px(44.))
            .flex_shrink_0()
            .cursor_pointer()
            .child(ico(
                if open {
                    "chevron-down"
                } else {
                    "chevron-right"
                },
                c.muted,
            ))
            .child(ico(if open { "folder-open" } else { "folder" }, c.blue))
            .child(bold().child(name.clone()))
            .child(muted(ids.len().to_string(), c))
            .on_click(cx.listener(move |s: &mut Self, _, _, cx| {
                if s.filtered() || s.by_status {
                    toggle(&mut s.collapsed, &id1)
                } else {
                    toggle(&mut s.board.closed, &id1);
                    s.save()
                }
                cx.notify()
            }));
        let n = ids
            .iter()
            .filter(|k| self.data[*k].flags(self.board.repos[*k].fetched)[1])
            .count();
        if n > 0 {
            bar = bar.child(tag(format!("{n} 需处理"), c.amber))
        }
        bar = bar
            .child(div().flex_1())
            .child(btn(
                cx,
                c,
                "复制分组工作树概况给 AI",
                "复制给 AI",
                "bot",
                move |s, _, cx| s.copy(snapshot::overview(&s.board, &s.data, &keys, &title), cx),
            ))
            .child(btn(
                cx,
                c,
                "获取本组可见仓库远端",
                "",
                "globe",
                move |s, _, _| s.panel = Panel::Confirm(ids.clone()),
            ));
        if self.board.groups.contains_key(&id) {
            let dest = id.clone();
            bar = bar
                .on_drop(cx.listener(move |s: &mut Self, p: &ExternalPaths, _, cx| {
                    cx.stop_propagation();
                    s.add(p.paths().to_vec(), Some(dest.clone()))
                }))
                .child(btn(
                    cx,
                    c,
                    "管理分组",
                    "",
                    "ellipsis",
                    move |s, _, _| s.panel = Panel::Group(id2.clone()),
                ))
                .child(self.handle(&id, &name, c));
            bar = self.drop_area(bar, &id, c, cx);
        }
        bar.into_any_element()
    }
    fn toolbar(&self, c: Palette, cx: &mut Cx) -> Div {
        let label = if self.fetching() {
            "获取中…"
        } else if self.board.auto {
            "远端获取 · 自动"
        } else {
            "远端获取"
        };
        h().px_5()
            .gap_2()
            .h(px(58.))
            .flex_shrink_0()
            .bg(rgb(c.card))
            .border_b_1()
            .border_color(rgb(c.line))
            .child(
                img(std::sync::Arc::new(Image::from_bytes(
                    ImageFormat::Png,
                    include_bytes!("../assets/mark.png").to_vec(),
                )))
                .size(px(34.)),
            )
            .child(bold().text_size(px(18.)).child("GitBoard"))
            .child(div().flex_1())
            .child(
                div()
                    .w(px(245.))
                    .child(Input::new(&self.search).cleanable(true)),
            )
            .child(command(
                cx,
                c,
                if self.pending.is_empty() {
                    "刷新本地"
                } else {
                    "检查中…"
                },
                |s, _, _| s.refresh(s.board.ordered()),
            ))
            .child(
                command(cx, c, label, |s, _, _| {
                    s.panel = if s.fetching() {
                        Panel::Report
                    } else {
                        Panel::Remote
                    }
                })
                .child(ico("chevron-down", c.muted)),
            )
            .child(btn(cx, c, "添加仓库 ⌘O", "", "plus", |s, _, cx| {
                s.pick(false, cx)
            }))
            .child(btn(cx, c, "新建分组", "", "folder", |s, w, cx| {
                s.edit(String::new(), w, cx)
            }))
            .child(btn(
                cx,
                c,
                "外观与设置",
                "",
                "settings-2",
                |s, _, _| s.panel = Panel::Settings,
            ))
    }
    fn filters(&self, has_groups: bool, c: Palette, cx: &mut Cx) -> Div {
        let mut tabs = h().p_1().gap_0p5().rounded_lg().bg(rgb(c.line));
        let flags: Vec<_> = self
            .board
            .repos
            .iter()
            .map(|(k, r)| self.data[k].flags(r.fetched))
            .collect();
        for (i, t) in FILTERS.iter().enumerate() {
            let count = flags.iter().filter(|f| f[i]).count();
            tabs = tabs.child(
                btn(cx, c, *t, *t, "", move |s, _, _| {
                    s.change_filter(if i == s.filter { 0 } else { i }, s.query.clone())
                })
                .child(bold().text_color(rgb(c.tone(i))).child(count.to_string()))
                .when(i == self.filter, |d| d.bg(rgb(c.card)).shadow_sm()),
            )
        }
        h().flex_shrink_0()
            .px_5()
            .pt_3()
            .pb_1()
            .gap_2()
            .child(tabs)
            .child(div().flex_1())
            .when(has_groups, |d| {
                d.child(btn(
                    cx,
                    c,
                    "全部展开或收起",
                    "",
                    "chevrons-up-down",
                    |s, _, _| {
                        let keys: Vec<_> = s
                            .lines()
                            .into_iter()
                            .filter_map(|l| {
                                if let Line::Group(k, _, _, _) = l {
                                    Some(k)
                                } else {
                                    None
                                }
                            })
                            .collect();
                        let closed = if s.filtered() || s.by_status {
                            &mut s.collapsed
                        } else {
                            &mut s.board.closed
                        };
                        if keys.iter().any(|k| closed.contains(k)) {
                            closed.clear()
                        } else {
                            closed.extend(keys)
                        }
                        s.save()
                    },
                ))
            })
            .child(btn(
                cx,
                c,
                "切换分组和状态视图",
                if self.by_status {
                    "按状态"
                } else {
                    "按分组"
                },
                "layout-dashboard",
                |s, _, _| {
                    s.by_status = !s.by_status;
                    s.collapsed.clear()
                },
            ))
    }
}

impl Workbench {
    fn detail(&self, r: &Row, c: Palette, cx: &mut Cx) -> Div {
        let k = r.0.clone();
        let repo = &self.board.repos[&k];
        let data = &self.data[&k];
        let alias = k.clone();
        let refresh = k.clone();
        let fetch = k.clone();
        let ai = k.clone();
        let mut body = v()
            .gap_3()
            .child(bold().text_lg().child(repo.label().to_string()))
            .child(muted(
                format!(
                    "检查 {}    上次获取 {}",
                    stamp(data.checked),
                    stamp(repo.fetched)
                ),
                c,
            ))
            .child(
                h().gap_1()
                    .child(command(cx, c, "显示名称", move |s, w, cx| {
                        s.edit(alias.clone(), w, cx)
                    }))
                    .child(command(cx, c, "刷新", move |s, _, _| {
                        s.refresh(vec![refresh.clone()])
                    }))
                    .child(command(cx, c, "获取远端", move |s, _, _| {
                        s.panel = Panel::Confirm(vec![fetch.clone()])
                    }))
                    .child(btn(cx, c, "复制给 AI", "", "bot", move |s, _, cx| {
                        s.copy(
                            snapshot::overview(&s.board, &s.data, std::slice::from_ref(&ai), ""),
                            cx,
                        )
                    })),
            );
        if !data.error.is_empty() {
            let path = repo.path.clone();
            body = body
                .child(btn(
                    cx,
                    c,
                    "复制仓库路径",
                    "复制仓库路径",
                    "copy",
                    move |s, _, cx| s.copy(path.clone(), cx),
                ))
                .child(tag(format!("状态不可用或过期 · {}", data.error), c.red))
                .child(repo.path.clone())
        }
        let mut order: Vec<_> = data.trees.iter().enumerate().collect();
        order.sort_by_key(|(_, t)| Some(&t.path) != r.1.as_ref());
        for (i, t) in order {
            let path = t.path.clone();
            let p = path.clone();
            let branch = t.branch.clone();
            let key = k.clone();
            let missing = t.missing;
            let mut bar = h()
                .gap_1()
                .child(bold().child(if i == 0 {
                    "主工作树"
                } else {
                    "附属工作树"
                }))
                .child(div().flex_1())
                .child(btn(
                    cx,
                    c,
                    "复制路径",
                    "路径",
                    "copy",
                    move |s, _, cx| s.copy(path.clone(), cx),
                ))
                .child(btn(
                    cx,
                    c,
                    "复制分支",
                    "分支",
                    "copy",
                    move |s, _, cx| s.copy(branch.clone(), cx),
                ));
            if i > 0 && data.error.is_empty() {
                if let Some(reason) = t.blocked(false) {
                    bar = bar.child(muted(reason, c))
                } else {
                    bar = bar.child(
                        btn(
                            cx,
                            c,
                            "删除附属工作树",
                            "删除…",
                            "",
                            move |s, _, _| s.review(key.clone(), p.clone(), missing),
                        )
                        .text_color(rgb(c.red)),
                    )
                }
            }
            body = body.child(
                v().id(("tree", i))
                    .p_3()
                    .gap_1()
                    .rounded_lg()
                    .bg(rgb(c.bg))
                    .flex_shrink_0()
                    .child(bar)
                    .child(div().text_color(rgb(c.blue)).child(t.branch.clone()))
                    .child(muted(t.path.clone(), c))
                    .child(t.status(repo.fetched))
                    .child(muted(
                        format!(
                            "上游  {}   ·   {}",
                            if t.upstream.is_empty() {
                                "—"
                            } else {
                                &t.upstream
                            },
                            stamp(t.date)
                        ),
                        c,
                    ))
                    .child(format!(
                        "{}  {}",
                        t.head.get(..8).unwrap_or_default(),
                        t.subject
                    )),
            );
        }
        for remote in [false, true] {
            let list: Vec<_> = data
                .branches
                .iter()
                .filter(|b| b.starts_with("remotes/") == remote)
                .collect();
            body = body.child(bold().child(format!(
                "{}  {}",
                if remote {
                    "远端跟踪分支"
                } else {
                    "本地分支"
                },
                list.len()
            )));
            for (j, b) in list.into_iter().enumerate() {
                let name = b.clone();
                let active = data.trees.iter().any(|t| t.branch == *b);
                body = body.child(
                    h().id((if remote { "remote" } else { "local" }, j))
                        .gap_2()
                        .child(div().flex_1().child(b.clone()))
                        .when(active, |d| d.child(tag("已检出".into(), c.green)))
                        .child(btn(
                            cx,
                            c,
                            "复制分支名",
                            "",
                            "copy",
                            move |s, _, cx| s.copy(name.clone(), cx),
                        )),
                )
            }
        }
        let mut choices = h().flex_wrap().gap_1();
        for (id, label) in snapshot::KINDS {
            let key = k.clone();
            choices = choices.child(
                command(cx, c, label, move |s, _, _| {
                    if let Some(repo) = s.board.repos.get_mut(&key) {
                        repo.kind = id.into();
                        s.save()
                    }
                })
                .when(repo.kind == id, |d| d.bg(rgb(c.selected))),
            )
        }
        body = body.child(bold().child("项目类型")).child(choices);
        let mut targets = h().flex_wrap().gap_1();
        for dest in self
            .board
            .root
            .iter()
            .filter(|g| self.board.groups.contains_key(*g))
            .cloned()
            .chain([String::new()])
        {
            let key = k.clone();
            let label = self
                .board
                .groups
                .get(&dest)
                .map(|g| g.name.clone())
                .unwrap_or_else(|| "顶层".into());
            targets = targets.child(btn(
                cx,
                c,
                format!("移动到 {label}"),
                label,
                "folder",
                move |s, _, _| {
                    s.board.move_to(
                        std::slice::from_ref(&key),
                        &dest,
                        if dest.is_empty() { 1 } else { 0 },
                    );
                    s.save()
                },
            ))
        }
        body = body.child(bold().child("移动到")).child(targets);
        body.child(
            command(cx, c, "从看板移除仓库…", move |s, _, _| {
                s.panel = Panel::Forget(k.clone())
            })
            .text_color(rgb(c.red)),
        )
    }
    fn settings(&self, c: Palette, cx: &mut Cx) -> Div {
        let mut body = v().gap_3().child(bold().child("外观"));
        let mut bar = h().gap_1();
        for (value, name) in [("system", "跟随系统"), ("light", "浅色"), ("dark", "深色")] {
            bar = bar.child(
                command(cx, c, name, move |s, w, cx| {
                    s.board.theme = value.into();
                    s.appearance(w, cx);
                    s.save()
                })
                .when(value == self.board.theme, |d| d.bg(rgb(c.selected))),
            )
        }
        body = body.child(bar);
        for (terminal, title, apps) in [
            (false, "Git 客户端", backend::CLIENTS),
            (true, "默认终端", backend::TERMINALS),
        ] {
            body = body.child(bold().child(title));
            let chosen = backend::app_name(if terminal {
                &self.board.terminal
            } else {
                &self.board.client
            });
            let mut apps_bar = h().id(title).gap_1().flex_wrap();
            let auto = if terminal { "terminal" } else { "auto" };
            for &name in std::iter::once(&auto).chain(apps.iter()) {
                if name != auto && !backend::installed(name) && chosen != name {
                    continue;
                }
                apps_bar = apps_bar.child(
                    command(
                        cx,
                        c,
                        if name == auto { "自动检测" } else { name },
                        move |s, _, _| {
                            if terminal {
                                s.board.terminal = name.into()
                            } else {
                                s.board.client = name.into()
                            }
                            s.save()
                        },
                    )
                    .when(chosen == name, |d| d.bg(rgb(c.selected))),
                )
            }
            body = body.child(apps_bar);
        }
        if !self.board.custom.is_empty() {
            body = body.child(
                btn(
                    cx,
                    c,
                    "使用自定义终端",
                    basename(&self.board.custom),
                    "square-terminal",
                    |s, _, _| {
                        s.board.terminal = "custom".into();
                        s.save()
                    },
                )
                .when(self.board.terminal == "custom", |d| d.bg(rgb(c.selected))),
            )
        }
        body.child(command(cx, c, "选择其他终端应用…", |s, _, cx| {
            s.pick(true, cx)
        }))
        .child(bold().child("仓库与分组"))
        .child(command(cx, c, "应用最新状态排序", |s, _, _| {
            let rank = |k: &String| {
                s.data
                    .get(k)
                    .map(|d| {
                        if d.trees.iter().any(|t| t.conflicts > 0) {
                            0
                        } else {
                            d.rank(s.board.repos[k].fetched)
                        }
                    })
                    .unwrap_or(9)
            };
            for g in s.board.groups.values_mut() {
                g.items.sort_by_key(rank)
            }
            let mut ids: Vec<_> = s
                .board
                .root
                .iter()
                .filter(|k| s.board.repos.contains_key(*k))
                .cloned()
                .collect();
            ids.sort_by_key(rank);
            let mut sorted = ids.into_iter();
            for k in &mut s.board.root {
                if s.board.repos.contains_key(k) {
                    *k = sorted.next().unwrap()
                }
            }
            s.panel = Panel::Closed;
            s.save()
        }))
        .child(command(cx, c, "从 SourceTree 增量导入", |s, _, _| {
            s.import(false)
        }))
        .child(command(
            cx,
            c,
            "用 SourceTree 书签替换布局…",
            |s, _, _| s.panel = Panel::Replace,
        ))
        .child(muted(
            "⌘F 搜索   ⌘R 刷新   ⌘⇧F 获取选中仓库   ⌘C 复制分支   ← → 收展   空格 查看详情",
            c,
        ))
    }
    fn panel(&self, c: Palette, cx: &mut Cx) -> Option<AnyElement> {
        let mut body = v().gap_3();
        let title;
        match &self.panel {
            Panel::Closed => return None,
            Panel::Details(r) => {
                title = "仓库详情";
                body = self.detail(r, c, cx)
            }
            Panel::Settings => {
                title = "设置";
                body = self.settings(c, cx)
            }
            Panel::Group(k) => {
                title = "管理分组";
                let rename = k.clone();
                let forget = k.clone();
                let ids = self.board.groups[k].items.clone();
                body = body
                    .child(bold().child(self.board.groups[k].name.clone()))
                    .child(command(cx, c, "添加仓库到此分组…", |s, _, cx| {
                        s.pick(false, cx)
                    }))
                    .child(command(cx, c, "重命名", move |s, w, cx| {
                        s.edit(rename.clone(), w, cx)
                    }))
                    .child(command(cx, c, "刷新本组", move |s, _, _| {
                        s.refresh(ids.clone())
                    }))
                    .child(command(cx, c, "解散分组…", move |s, _, _| {
                        s.panel = Panel::Forget(forget.clone())
                    }))
            }
            Panel::Edit(k) => {
                title = if k.is_empty() {
                    "新建分组"
                } else if self.board.groups.contains_key(k) {
                    "重命名分组"
                } else {
                    "修改显示名称"
                };
                if let Some(r) = self.board.repos.get(k) {
                    body = body.child(muted(format!("原名 {} · 清空可恢复原名", r.name), c))
                }
                body = body
                    .child(Input::new(&self.edit).cleanable(true))
                    .child(muted(self.notice.clone(), c))
                    .child(command(cx, c, "保存", |s, w, cx| s.submit(w, cx)))
            }
            Panel::Forget(key) => {
                title = "确认从看板移除？";
                let k = key.clone();
                let name = self
                    .board
                    .groups
                    .get(key)
                    .map(|g| g.name.clone())
                    .unwrap_or_else(|| self.board.repos[key].label().into());
                body = body
                    .child(name)
                    .child("只修改看板布局，组内仓库会移至顶层。磁盘文件和 Git 分支保留。")
                    .child(command(cx, c, "确认移除", move |s, _, _| {
                        s.board.forget(&k);
                        s.data.remove(&k);
                        s.selected.clear();
                        s.current = None;
                        s.panel = Panel::Closed;
                        s.update_watch();
                        s.save()
                    }))
            }
            Panel::Replace => {
                title = "替换当前布局？";
                body = body
                    .child("仅保留 SourceTree 书签中的分组与仓库。磁盘文件保持不变。")
                    .child(command(cx, c, "确认替换", |s, _, _| s.import(true)))
            }
            Panel::Remote => {
                title = "远端获取";
                body = body
                    .child(muted(
                        "本地刷新只读取已有引用。自动模式仅在应用运行时生效。",
                        c,
                    ))
                    .child(command(
                        cx,
                        c,
                        if self.board.auto {
                            "✓ 每 15 分钟自动获取 · 切换为手动"
                        } else {
                            "✓ 手动获取 · 开启每 15 分钟自动获取"
                        },
                        |s, _, _| {
                            s.board.auto = !s.board.auto;
                            s.next = Instant::now() + Duration::from_secs(900);
                            s.save()
                        },
                    ))
                    .child(command(cx, c, "立即获取全部远端…", |s, _, _| {
                        s.panel = Panel::Confirm(s.board.ordered())
                    }));
                if self.report.is_some() {
                    body = body.child(command(cx, c, "查看上次获取结果", |s, _, _| {
                        s.panel = Panel::Report
                    }))
                }
                if !self.fetching() && !self.manual && self.last_manual.is_some() {
                    body = body.child(command(cx, c, "上次手动结果", |s, _, _| {
                        std::mem::swap(&mut s.report, &mut s.last_manual);
                        s.manual = true;
                        s.panel = Panel::Report
                    }))
                }
            }
            Panel::Confirm(keys) => {
                title = "确认获取远端？";
                let ids = keys.clone();
                body = body
                    .child(format!(
                        "将连接 {} 个仓库的远端，更新本地引用，不合并代码。",
                        ids.len()
                    ))
                    .child(command(cx, c, "获取远端", move |s, _, _| {
                        s.fetch(ids.clone(), true)
                    }));
                for k in keys {
                    if let Some(r) = self.board.repos.get(k) {
                        body = body.child(muted(r.label().to_string(), c))
                    }
                }
            }
            Panel::Report => {
                let r = self.report.as_ref()?;
                title = if r.finish == 0 {
                    "获取中"
                } else if !self.pending.is_empty() {
                    "正在刷新看板"
                } else {
                    "获取结果"
                };
                let mut failed = vec![];
                let mut ok = 0;
                let mut skipped = 0;
                for (k, name, phase) in &r.rows {
                    let (status, tone) = match phase {
                        Phase::Waiting => ("等待".into(), c.muted),
                        Phase::Running => ("获取中".into(), c.blue),
                        Phase::Ok => {
                            ok += 1;
                            ("成功".into(), c.green)
                        }
                        Phase::Unavailable => {
                            skipped += 1;
                            ("跳过 · 本地仓库不可用".into(), c.muted)
                        }
                        Phase::Skip => {
                            skipped += 1;
                            ("跳过 · 无远端".into(), c.muted)
                        }
                        Phase::Failure(e) => {
                            failed.push(k.clone());
                            (format!("失败 · {e}"), c.red)
                        }
                    };
                    body = body.child(
                        h().justify_between()
                            .child(name.clone())
                            .child(tag(status, tone)),
                    )
                }
                body = v()
                    .gap_3()
                    .child(muted(
                        format!(
                            "{}   成功 {ok}   失败 {}   跳过 {skipped}   共 {}",
                            stamp(r.start),
                            failed.len(),
                            r.rows.len()
                        ),
                        c,
                    ))
                    .child(body);
                if !failed.is_empty() && r.finish != 0 {
                    body = body.child(command(cx, c, "重试失败仓库…", move |s, _, _| {
                        s.panel = Panel::Confirm(failed.clone())
                    }))
                }
            }
            Panel::Checking(_, p) => {
                title = "正在核验工作树";
                body = body.child(p.clone())
            }
            Panel::Delete(_, p, r) => {
                title = if r.missing {
                    "移除失联登记？"
                } else {
                    "删除附属工作树？"
                };
                body = body
                    .child(bold().child(p.clone()))
                    .child("仅处理这一条，保留本地分支。确认后将重新核验。");
                if r.detached || r.missing {
                    body = body.child("可核验的本地提交会保存在 refs/gitboard/recovery/ 下。")
                }
                if !r.missing {
                    body = body.child(div().text_color(rgb(c.red)).child(format!(
                        "目录及以下 {} 个 Git 忽略项会被删除，无法撤销。",
                        r.ignored.len()
                    )));
                    for item in &r.ignored {
                        body = body.child(muted(format!("{item:?}"), c))
                    }
                }
                body = body
                    .child(command(cx, c, "确认删除", |s, _, _| s.delete()).text_color(rgb(c.red)))
            }
            Panel::Message(message) => {
                title = "提示";
                body = body.child(message.clone())
            }
        }
        let detail = matches!(self.panel, Panel::Details(_));
        let card = v()
            .id(SharedString::from(format!("panel-{title}")))
            .occlude()
            .bg(rgb(c.card))
            .shadow_lg()
            .w(px(450.))
            .max_h(relative(0.93))
            .rounded_xl()
            .p_5()
            .gap_3()
            .child(
                h().justify_between()
                    .child(bold().text_size(px(16.)).child(title))
                    .child(btn(cx, c, "关闭 Esc", "关闭", "close", |s, _, _| {
                        s.panel = Panel::Closed
                    })),
            )
            .child(
                div()
                    .id("content")
                    .min_h_0()
                    .overflow_y_scroll()
                    .child(body.pb_2()),
            );
        Some(
            div()
                .absolute()
                .inset_0()
                .flex()
                .items_center()
                .when(detail, |d| d.justify_end().pr_3())
                .when(!detail, |d| d.justify_center())
                .child(
                    div()
                        .id("dim")
                        .absolute()
                        .inset_0()
                        .occlude()
                        .bg(rgba(if detail { 0x101e361c } else { 0x101e364d }))
                        .on_click(cx.listener(|s: &mut Self, _, w, cx| {
                            s.panel = Panel::Closed;
                            s.focus.focus(w);
                            cx.notify()
                        })),
                )
                .child(card)
                .into_any_element(),
        )
    }
}
impl Render for Workbench {
    fn render(&mut self, _w: &mut Window, cx: &mut Cx) -> impl IntoElement {
        let c = Palette::new(self.dark);
        let lines = self.lines();
        let mut table = v()
            .id("rows")
            .flex_1()
            .min_h_0()
            .overflow_y_scroll()
            .track_scroll(&self.scroll)
            .px_5()
            .pb_5();
        if lines.is_empty() {
            table = table.child(
                v().items_center()
                    .pt(px(110.))
                    .gap_4()
                    .child(ico("layout-dashboard", c.blue).size(px(36.)))
                    .child(bold().text_lg().child(if self.filtered() {
                        "没有符合条件的仓库"
                    } else {
                        "将仓库文件夹拖到这里"
                    }))
                    .child(if self.filtered() {
                        command(cx, c, "清除筛选", |s, w, cx| {
                            s.search.update(cx, |i, cx| i.set_value("", w, cx));
                            s.change_filter(0, String::new())
                        })
                    } else {
                        command(cx, c, "添加本地仓库", |s, _, cx| s.pick(false, cx))
                    }),
            )
        }
        let has_groups = lines.iter().any(|l| matches!(l, Line::Group(..)));
        let mut after_group = false;
        for line in lines {
            table = table.child(match line {
                Line::Group(k, name, keys, open) => {
                    after_group = !self.by_status;
                    self.group_line(k, name, keys, open, c, cx)
                }
                Line::Entry(r) if r.1.is_some() => {
                    let id = SharedString::from(format!("reveal-{r:?}"));
                    div()
                        .flex_shrink_0()
                        .child(self.entry(r, c, cx))
                        .with_animation(id, Animation::new(Duration::from_millis(155)), |d, t| {
                            d.opacity(t)
                        })
                        .into_any_element()
                }
                Line::Entry(r) if after_group && self.board.root.contains(&r.0) => {
                    after_group = false;
                    div()
                        .pt_2()
                        .flex_shrink_0()
                        .child(self.entry(r, c, cx))
                        .into_any_element()
                }
                Line::Entry(r) => self.entry(r, c, cx),
                Line::Fold(k, n) => btn(
                    cx,
                    c,
                    format!("干净工作树 {k}"),
                    format!("{} 个干净工作树", n),
                    if self.quiet.contains(&k) {
                        "chevron-down"
                    } else {
                        "chevron-right"
                    },
                    move |s, _, _| toggle(&mut s.quiet, &k),
                )
                .pl(px(53.))
                .bg(rgb(c.card))
                .into_any_element(),
            })
        }
        if !self.filtered() && !self.by_status && !self.board.repos.is_empty() {
            table = table.child(
                self.drop_area(
                    h().id("root-end")
                        .h(px(40.))
                        .justify_center()
                        .flex_shrink_0()
                        .child(muted("拖到此处移至顶层", c)),
                    "",
                    c,
                    cx,
                ),
            )
        }
        let trees: usize = self.data.values().map(|s| s.trees.len()).sum();
        let t = self.data.values().map(|s| s.checked).max().unwrap_or(0);
        let footer = h()
            .h(px(36.))
            .px_5()
            .gap_3()
            .bg(rgb(c.card))
            .border_t_1()
            .border_color(rgb(c.line))
            .flex_shrink_0()
            .child(muted(
                format!(
                    "{} 个仓库   ·   {trees} 个工作树    本地检查 {}",
                    self.board.repos.len(),
                    stamp(t)
                ),
                c,
            ))
            .child(
                muted(
                    if self.removing {
                        "正在清理…".into()
                    } else {
                        self.notice.clone()
                    },
                    c,
                )
                .truncate()
                .flex_1(),
            )
            .child(btn(
                cx,
                c,
                "设置默认 Git 客户端",
                if self.board.client == "auto" {
                    "自动"
                } else {
                    backend::app_name(&self.board.client)
                }
                .to_string(),
                "external-link",
                |s, _, _| s.panel = Panel::Settings,
            ))
            .child(btn(
                cx,
                c,
                "设置默认终端",
                if self.board.terminal == "terminal" {
                    "自动".into()
                } else {
                    basename(backend::app_name(&self.terminal()))
                },
                "square-terminal",
                |s, _, _| s.panel = Panel::Settings,
            ));
        v().id("board")
            .track_focus(&self.focus)
            .relative()
            .size_full()
            .text_size(px(13.))
            .text_color(rgb(c.ink))
            .bg(rgb(c.bg))
            .on_action(cx.listener(|s, _: &AddRepo, _, cx| s.pick(false, cx)))
            .on_action(cx.listener(|s, _: &FindRepo, w, cx| {
                s.panel = Panel::Closed;
                s.search.update(cx, |i, cx| i.focus(w, cx));
                cx.notify()
            }))
            .on_action(cx.listener(|s, _: &Refresh, _, cx| {
                s.refresh(s.board.ordered());
                cx.notify()
            }))
            .on_action(cx.listener(|s, _: &Preferences, w, cx| {
                s.focus.focus(w);
                s.panel = Panel::Settings;
                cx.notify()
            }))
            .on_action(cx.listener(|s, _: &NewGroup, w, cx| {
                s.edit(String::new(), w, cx);
                cx.notify()
            }))
            .on_action(cx.listener(|s, _: &FetchAll, w, cx| {
                s.focus.focus(w);
                s.panel = Panel::Confirm(s.board.ordered());
                cx.notify()
            }))
            .on_key_down(cx.listener(Self::key))
            .on_drop(cx.listener(|s: &mut Self, paths: &ExternalPaths, _, _| {
                if matches!(s.panel, Panel::Closed) {
                    s.add(paths.paths().to_vec(), None)
                }
            }))
            .child(self.toolbar(c, cx))
            .child(self.filters(has_groups, c, cx))
            .child(table)
            .child(footer)
            .children(self.panel(c, cx))
    }
}
