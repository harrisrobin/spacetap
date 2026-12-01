//! The Dock's `⌘Tab` and `⌘⇧Tab`: WindowServer symbolic hotkeys `1` and `2`, switched through
//! SkyLight's private `CGSSetSymbolicHotKeyEnabled` and read through `CGSIsSymbolicHotKeyEnabled`.
//!
//! Both are resolved at run time with `dlsym`, like `_AXUIElementGetWindow`: when a macOS release
//! drops them, the `⌘Tab` switcher Lab stays off and nothing else changes. Turning them off is
//! session-wide and outlives the process that did it, so only the
//! [`SymbolicHotKeyGuard`](crate::input_supervisor::symbolic_guard::SymbolicHotKeyGuard) turns
//! them off, under a watchdog process that turns them back on the moment the agent dies.

use std::{
    ffi::{CStr, c_void},
    sync::OnceLock,
};

use crate::input_supervisor::symbolic_guard::{self, CommandTabSwitch};

/// Symbolic hotkey `1`: the Dock's `⌘Tab`.
pub const COMMAND_TAB: u32 = 1;
/// Symbolic hotkey `2`: the Dock's `⌘⇧Tab`.
pub const COMMAND_SHIFT_TAB: u32 = 2;

/// The argument that makes `spaceman-agent` the watchdog instead of the app.
pub const WATCHDOG_FLAG: &str = symbolic_guard::WATCHDOG_FLAG;

const SKYLIGHT: &CStr = c"/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight";

/// `CGError CGSSetSymbolicHotKeyEnabled(CGSSymbolicHotKey, bool)`.
type SetEnabled = unsafe extern "C" fn(u32, bool) -> i32;
/// `bool CGSIsSymbolicHotKeyEnabled(CGSSymbolicHotKey)`.
type IsEnabled = unsafe extern "C" fn(u32) -> bool;

struct SkyLight {
    set_enabled: SetEnabled,
    is_enabled: IsEnabled,
}

fn skylight() -> Option<&'static SkyLight> {
    static FUNCTIONS: OnceLock<Option<SkyLight>> = OnceLock::new();
    FUNCTIONS
        .get_or_init(|| {
            let set = symbol(c"CGSSetSymbolicHotKeyEnabled")?;
            let is = symbol(c"CGSIsSymbolicHotKeyEnabled")?;
            // SAFETY: both symbols have the C signatures `SetEnabled` and `IsEnabled` declare,
            // unchanged since Mac OS X 10.5.
            Some(unsafe {
                SkyLight {
                    set_enabled: std::mem::transmute::<*mut c_void, SetEnabled>(set),
                    is_enabled: std::mem::transmute::<*mut c_void, IsEnabled>(is),
                }
            })
        })
        .as_ref()
}

/// `name` from the images already loaded (CoreGraphics re-exports SkyLight), else from SkyLight.
fn symbol(name: &CStr) -> Option<*mut c_void> {
    // SAFETY: looks a C symbol up by a NUL-terminated name in the images already loaded.
    let loaded = unsafe { libc::dlsym(libc::RTLD_DEFAULT, name.as_ptr()) };
    if !loaded.is_null() {
        return Some(loaded);
    }
    // SAFETY: SkyLight is a system framework; a handle that fails to open is null and unused.
    let handle = unsafe { libc::dlopen(SKYLIGHT.as_ptr(), libc::RTLD_LAZY | libc::RTLD_LOCAL) };
    if handle.is_null() {
        return None;
    }
    // SAFETY: `handle` is a live `dlopen` handle, kept open for the process's lifetime.
    let found = unsafe { libc::dlsym(handle, name.as_ptr()) };
    (!found.is_null()).then_some(found)
}

/// Whether this macOS has both symbols.
#[must_use]
pub fn available() -> bool {
    skylight().is_some()
}

/// Whether the Dock's `⌘Tab` and `⌘⇧Tab` are both on; `None` when the symbols are missing.
#[must_use]
pub fn command_tab_enabled() -> Option<bool> {
    let skylight = skylight()?;
    // SAFETY: a read of two symbolic hotkey IDs; no pointers cross.
    Some(unsafe { (skylight.is_enabled)(COMMAND_TAB) && (skylight.is_enabled)(COMMAND_SHIFT_TAB) })
}

/// Turns both off or on. Private: only the guard turns them off.
fn set_command_tab_enabled(enabled: bool) -> Result<(), String> {
    let skylight = skylight().ok_or("SkyLight's symbolic hotkey functions are unavailable")?;
    for hotkey in [COMMAND_TAB, COMMAND_SHIFT_TAB] {
        // SAFETY: plain integer and bool arguments; no pointers cross.
        let error = unsafe { (skylight.set_enabled)(hotkey, enabled) };
        if error != 0 {
            return Err(format!(
                "CGSSetSymbolicHotKeyEnabled({hotkey}, {enabled}) failed ({error})"
            ));
        }
    }
    Ok(())
}

/// The real switch the guard and the watchdog flip.
#[derive(Clone, Copy, Debug, Default)]
pub(crate) struct SkyLightSwitch;

impl CommandTabSwitch for SkyLightSwitch {
    fn set_enabled(&self, enabled: bool) -> Result<(), String> {
        set_command_tab_enabled(enabled)
    }

    fn is_enabled(&self) -> Option<bool> {
        command_tab_enabled()
    }
}

/// Turns the Dock's `⌘Tab` and `⌘⇧Tab` back on whatever turned them off, and forgets any record
/// of Spaceman having done so: `spaceman ctl restore-command-tab`.
pub fn restore_command_tab() -> Result<String, String> {
    set_command_tab_enabled(true)?;
    if let Some(marker) = symbolic_guard::marker_path() {
        symbolic_guard::remove_marker(&marker);
    }
    match command_tab_enabled() {
        Some(true) => Ok("native ⌘Tab and ⌘⇧Tab are on".into()),
        _ => Err("asked macOS to turn ⌘Tab back on, but it still reads as off".into()),
    }
}

/// What `spaceman doctor` says about Spaceman owning `⌘Tab` now.
#[must_use]
pub fn override_status() -> String {
    let marker = symbolic_guard::marker_path().and_then(|path| symbolic_guard::read_marker(&path));
    symbolic_guard::describe(command_tab_enabled(), marker.as_ref(), process_alive)
}

fn process_alive(pid: u32) -> bool {
    let Ok(pid) = libc::pid_t::try_from(pid) else {
        return false;
    };
    // SAFETY: signal 0 only checks that the process exists; nothing is delivered.
    unsafe { libc::kill(pid, 0) == 0 }
}

/// Turns the Dock's `⌘Tab` back on if a Spaceman record says Spaceman left it off, as the agent
/// starts. Another app's choice (no record) is left alone.
pub(crate) fn recover_at_startup() -> Option<String> {
    let marker = symbolic_guard::marker_path()?;
    symbolic_guard::recover(&SkyLightSwitch, &marker)
}

/// Restores `⌘Tab` from a panic on the main thread, where the agent cannot go on. A worker
/// thread's panic stops tiling through the normal path, which disarms the guard itself.
pub(crate) fn install_panic_hook() {
    let previous = std::panic::take_hook();
    std::panic::set_hook(Box::new(move |info| {
        if std::thread::current().name() == Some("main")
            && let Some(marker) = symbolic_guard::marker_path()
        {
            drop(symbolic_guard::recover(&SkyLightSwitch, &marker));
        }
        previous(info);
    }));
}

/// `spaceman-agent --symbolic-hotkey-watchdog`: waits, at no CPU, for the agent's end of the
/// pipe on standard input to close (a clean exit, a crash or `kill -9` alike), then turns the
/// Dock's `⌘Tab` and `⌘⇧Tab` back on, but only when the agent armed it first: a pipe closed
/// before Spaceman turned them off, or while another app had them off, restores nothing.
pub fn run_watchdog() {
    for signal in [libc::SIGINT, libc::SIGTERM, libc::SIGHUP, libc::SIGPIPE] {
        // SAFETY: ignoring a signal installs no handler code. The watchdog must outlive the
        // agent's own signals and only ever exits on end of file.
        unsafe { libc::signal(signal, libc::SIG_IGN) };
    }
    // Resolve SkyLight and open the WindowServer connection now, so end of file costs one call,
    // then tell the agent it may turn ⌘Tab off. Without SkyLight it never says so.
    if command_tab_enabled().is_some() {
        let mut said = std::io::stdout().lock();
        drop(
            std::io::Write::write_all(&mut said, b"ready\n")
                .and_then(|()| std::io::Write::flush(&mut said)),
        );
    }
    symbolic_guard::watch_until_eof(std::io::stdin().lock(), || {
        drop(set_command_tab_enabled(true));
        if let Some(marker) = symbolic_guard::marker_path() {
            symbolic_guard::remove_marker_of(&marker, std::process::id());
        }
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn skylight_resolves_and_a_restore_leaves_command_tab_on() {
        // Never turns anything off. When macOS (or another app such as AltTab) has ⌘Tab off,
        // the test leaves it that way rather than take it from them.
        if !available() || command_tab_enabled() != Some(true) {
            return;
        }
        SkyLightSwitch.set_enabled(true).unwrap();
        assert_eq!(command_tab_enabled(), Some(true));
    }
}
