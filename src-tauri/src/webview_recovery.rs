//! Bounded recovery for a WebKitGTK web-content process crash.
//!
//! A crashed `WebKitWebProcess` leaves the Tauri window alive but blank: the page
//! can no longer repaint, answer IPC, or show its own error UI. WebKit does not
//! reload on its own, so the shell does, up to a small budget inside a time
//! window. The crash is always logged at `error!`; recovery never hides it from
//! the validation harness.
//!
//! Once the budget is exhausted the window stops reloading and the user gets a
//! native dialog (the page cannot draw one): *Reload* is the explicit retry that
//! resets the budget, *Quit* leaves the application. The project whose renderer
//! crashed repeatedly is recorded in `renderer-crash.json`; session restoration
//! skips it on the next start until the user opens it explicitly, which clears
//! the record. This prevents a workspace that crashes on load from producing a
//! restart loop while keeping a normal restore for everything else.
//!
//! The marker and the in-memory budgets are bounded, never contain file
//! contents, and are removed once the project opens again.

use parking_lot::Mutex;
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, HashMap};
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};
use tauri::{AppHandle, Manager, Webview, Wry, plugin};
use webkit2gtk::{WebProcessTerminationReason, WebView, WebViewExt};

/// Crashes tolerated inside [`CRASH_WINDOW`] before reloading stops.
const MAX_CRASHES: usize = 3;
/// A crash older than this no longer counts against the budget.
const CRASH_WINDOW: Duration = Duration::from_secs(300);
/// How long a crash record keeps session restoration away from its project.
const BLOCK_TTL: u64 = 24 * 60 * 60;
/// Upper bound for the marker file, so logging a crash never grows without limit.
const MAX_MARKERS: usize = 20;
const MARKER_FILE: &str = "renderer-crash.json";

#[derive(Default)]
struct Recovery {
    windows: Mutex<HashMap<String, WindowState>>,
}

#[derive(Default)]
struct WindowState {
    crashes: Vec<Instant>,
    reloading: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct CrashRecord {
    /// Crashes seen before reloading stopped.
    count: u32,
    /// Last crash, seconds since the Unix epoch.
    last_unix: u64,
}

fn now_unix() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0)
}

fn marker_path(config_dir: &Path) -> PathBuf {
    config_dir.join(MARKER_FILE)
}

fn read_markers(config_dir: &Path) -> BTreeMap<String, CrashRecord> {
    match std::fs::read(marker_path(config_dir)) {
        Ok(bytes) => serde_json::from_slice(&bytes).unwrap_or_else(|error| {
            tracing::warn!(%error, "ignoring an unreadable renderer crash marker");
            BTreeMap::new()
        }),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => BTreeMap::new(),
        Err(error) => {
            tracing::warn!(%error, "cannot read the renderer crash markers");
            BTreeMap::new()
        }
    }
}

/// Records are rewritten atomically; a failure only loses the restore guard.
fn write_markers(config_dir: &Path, markers: &BTreeMap<String, CrashRecord>) {
    if markers.is_empty() {
        let _ = std::fs::remove_file(marker_path(config_dir));
        return;
    }
    let Ok(bytes) = serde_json::to_vec_pretty(markers) else { return };
    if let Err(error) = ide_vfs::write_atomic(&marker_path(config_dir), &bytes) {
        tracing::warn!(%error, "cannot write the renderer crash markers");
    }
}

fn retain_recent(markers: &mut BTreeMap<String, CrashRecord>) {
    if markers.len() <= MAX_MARKERS {
        return;
    }
    let mut entries: Vec<(String, u64)> = markers.iter().map(|(key, record)| (key.clone(), record.last_unix)).collect();
    entries.sort_by_key(|(_, at)| *at);
    for (key, _) in entries.into_iter().take(markers.len() - MAX_MARKERS) {
        markers.remove(&key);
    }
}

/// Projects whose renderer crashed repeatedly and that session restoration must skip.
pub fn blocked_projects(config_dir: &Path) -> std::collections::HashSet<PathBuf> {
    let cutoff = now_unix().saturating_sub(BLOCK_TTL);
    read_markers(config_dir)
        .into_iter()
        .filter(|(_, record)| record.last_unix >= cutoff)
        .map(|(path, _)| PathBuf::from(path))
        .collect()
}

/// The user opened `project` explicitly: it may be restored again.
pub fn clear_project(config_dir: &Path, project: &Path) {
    if !marker_path(config_dir).exists() {
        return;
    }
    let key = project.to_string_lossy();
    let mut markers = read_markers(config_dir);
    if markers.remove(key.as_ref()).is_some() {
        write_markers(config_dir, &markers);
        tracing::info!(project = %project.display(), "cleared the renderer crash record after an explicit open");
    }
}

fn block_project(app: &AppHandle, project: &Path, count: usize) {
    let Some(state) = app.try_state::<crate::state::AppState>() else { return };
    let mut markers = read_markers(&state.config_dir);
    markers.insert(
        project.to_string_lossy().into_owned(),
        CrashRecord { count: u32::try_from(count).unwrap_or(u32::MAX), last_unix: now_unix() },
    );
    retain_recent(&mut markers);
    write_markers(&state.config_dir, &markers);
}

/// The project a window label has open, if the backend already assigned one.
fn project_of(app: &AppHandle, label: &str) -> Option<PathBuf> {
    crate::windows::window_project_path(app, label)
}

#[allow(clippy::disallowed_methods)]
fn install(webview: Webview) {
    let app = webview.app_handle().clone();
    let label = webview.label().to_owned();
    let result = webview.with_webview(move |platform| {
        let app = app.clone();
        let label = label.clone();
        platform.inner().connect_web_process_terminated(move |view, reason| {
            on_terminated(view, &app, &label, reason);
        });
    });
    if let Err(error) = result {
        tracing::warn!(window = webview.label(), %error, "cannot monitor WebKit web-process crashes");
    }
}

fn on_terminated(_view: &WebView, app: &AppHandle, label: &str, reason: WebProcessTerminationReason) {
    // Closing a web view terminates its process through the API: expected.
    if reason == WebProcessTerminationReason::TerminatedByApi {
        return;
    }
    let project = project_of(app, label);
    let Some(recovery) = app.try_state::<Recovery>() else { return };
    let now = Instant::now();
    let (crashes, exhausted, schedule) = {
        let mut windows = recovery.windows.lock();
        let window = windows.entry(label.to_owned()).or_default();
        window.crashes.retain(|at| now.duration_since(*at) < CRASH_WINDOW);
        window.crashes.push(now);
        let crashes = window.crashes.len();
        if crashes >= MAX_CRASHES {
            (crashes, true, false)
        } else if window.reloading {
            (crashes, false, false)
        } else {
            window.reloading = true;
            (crashes, false, true)
        }
    };

    tracing::error!(
        window = label,
        ?reason,
        crashes,
        project = ?project,
        "WebKit web process terminated unexpectedly"
    );

    if exhausted {
        if let Some(project) = project.as_deref() {
            block_project(app, project, crashes);
        }
        ask_user(app, label);
    } else if schedule {
        schedule_reload(app.clone(), label.to_owned(), crashes);
    }
}

fn schedule_reload(app: AppHandle, label: String, attempt: usize) {
    let delay = Duration::from_millis(200 * attempt as u64).min(Duration::from_secs(2));
    let spawned = std::thread::Builder::new().name("webview-recovery".into()).spawn(move || {
        std::thread::sleep(delay);
        let app_for_main = app.clone();
        let _ = app.run_on_main_thread(move || reload(&app_for_main, &label));
    });
    if let Err(error) = spawned {
        tracing::error!(%error, "cannot schedule a web-view reload");
    }
}

/// Reloads a crashed page; WebKit starts a fresh web-content process for it.
#[allow(clippy::disallowed_methods)]
fn reload(app: &AppHandle, label: &str) {
    if let Some(state) = app.try_state::<Recovery>()
        && let Some(window) = state.windows.lock().get_mut(label)
    {
        window.reloading = false;
    }
    let Some(window) = app.get_webview_window(label) else { return };
    if let Err(error) = window.with_webview(|platform| platform.inner().reload()) {
        tracing::error!(window = label, %error, "cannot reload the crashed web view");
    }
}

/// The page is dead, so the retry prompt is a native dialog.
fn ask_user(app: &AppHandle, label: &str) {
    use tauri_plugin_dialog::{DialogExt, MessageDialogButtons, MessageDialogKind};
    let app = app.clone();
    let label = label.to_owned();
    app.dialog()
        .message(
            "The OpenIDEA web content process stopped repeatedly, so this window can no longer \
             repaint or respond.\n\nReload retries this window without losing the other windows. \
             Quit closes OpenIDEA. Its log has the crash details.",
        )
        .title("OpenIDEA")
        .kind(MessageDialogKind::Error)
        .buttons(MessageDialogButtons::OkCancelCustom("Reload".into(), "Quit".into()))
        .show(move |retry| {
            if retry {
                retry_window(&app, &label);
            } else {
                app.exit(1);
            }
        });
}

/// Explicit retry: reset the budget, forget the restore guard, reload once.
fn retry_window(app: &AppHandle, label: &str) {
    if let Some(state) = app.try_state::<Recovery>() {
        state.windows.lock().remove(label);
    }
    if let Some(project) = project_of(app, label)
        && let Some(state) = app.try_state::<crate::state::AppState>()
    {
        clear_project(&state.config_dir, &project);
    }
    let app_for_main = app.clone();
    let label = label.to_owned();
    let _ = app.run_on_main_thread(move || reload(&app_for_main, &label));
}

pub fn init() -> plugin::TauriPlugin<Wry> {
    plugin::Builder::new("webview-recovery")
        .setup(|app, _| {
            app.manage(Recovery::default());
            Ok(())
        })
        .on_webview_ready(install)
        .build()
}
