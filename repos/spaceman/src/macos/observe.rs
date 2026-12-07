//! Reading one running application's Accessibility windows and classifying each
//! normal-level (`kCGNormalWindowLevel`) `AXWindow` as tiled, floating, or ignored.

use std::collections::{HashMap, HashSet};

use objc2_app_kit::{NSApplicationActivationPolicy, NSRunningApplication};
use objc2_application_services::{AXError, AXUIElement};
use objc2_core_foundation::{CFArray, CFString};
use objc2_core_graphics::CGWindowID;

use crate::{AppObservation, ObservedApplication, ObservedWindow, PhysicalWindowId, Rect};

use super::{
    LOCK_SCREEN_BUNDLE_ID, app_instance_with_pid,
    apply::{cache_managed_window, prune_managed_app},
    ax::{
        application_element, attribute, cf_array_items, is_non_standard_window_element,
        is_settable, optional_bool_attribute, physical_window_id, set_ax_timeout,
    },
    classify::{
        DialogHint, TitleBar, TitleButton, WindowSubrole, is_chromium_popup, is_dialog,
        is_file_panel_identifier, is_ignored, needs_zoom_button,
    },
    is_own_application,
    window_attributes::{WindowAttribute, WindowAttributes},
};

pub(super) enum WindowObservation {
    Observed(ObservedWindow),
    Ignored,
}

// Matches the smallest tile the layout makes (and `resize` accepts), so a tile
// sized down to it stays managed instead of dropping out of its workspace (#702).
const MIN_MANAGEABLE_WINDOW_DIMENSION: i32 = crate::layout_tree::MIN_TILE_EXTENT;

pub(super) fn application_bundle_id(application: &NSRunningApplication) -> String {
    application
        .bundleIdentifier()
        .map_or_else(|| "unknown".into(), |value| value.to_string())
}

pub(super) fn observe_application(
    application: &NSRunningApplication,
    pid: i32,
    onscreen: &HashMap<CGWindowID, i64>,
    output: Rect,
    screen_locked: bool,
) -> Option<AppObservation> {
    if pid <= 0
        || pid == std::process::id() as i32
        || is_own_application(application)
        || application.isHidden()
    {
        return None;
    }

    let id = app_instance_with_pid(application, pid);
    let accessory = application.activationPolicy() == NSApplicationActivationPolicy::Accessory;
    let bundle_id = application_bundle_id(application);
    if bundle_id == LOCK_SCREEN_BUNDLE_ID {
        return None;
    }
    if screen_locked {
        return Some(AppObservation::Unavailable {
            app: id,
            error: "screen is locked".into(),
        });
    }
    let app_element = application_element(pid);

    let windows = match attribute::<CFArray>(&app_element, "AXWindows") {
        Ok(windows) => windows,
        Err(error) => {
            return Some(AppObservation::Unavailable {
                app: id,
                error: format!("AXWindows: {error:?}"),
            });
        }
    };

    let focused_element = match attribute::<AXUIElement>(&app_element, "AXFocusedWindow") {
        Ok(window) => Some(window),
        Err(AXError::NoValue | AXError::AttributeUnsupported) => None,
        Err(error) => {
            return Some(AppObservation::Unavailable {
                app: id,
                error: format!("AXFocusedWindow: {error:?}"),
            });
        }
    };
    let focused_id = focused_element
        .as_ref()
        .and_then(|window| physical_window_id(&id, window));
    let focused = focused_id
        .clone()
        .filter(|window| onscreen.contains_key(&window.window_id));
    let mut observed = Vec::new();
    let mut current_windows = HashSet::new();
    let elements = focused_element
        .as_deref()
        .into_iter()
        .map(|window| (window, focused_id.clone()))
        .chain(cf_array_items::<AXUIElement>(&windows).map(|window| (window, None)));
    for (window, known_id) in elements {
        set_ax_timeout(window);
        let Some(window_id) = known_id.or_else(|| physical_window_id(&id, window)) else {
            if is_non_standard_window_element(window) {
                continue;
            }
            return Some(AppObservation::Unavailable {
                app: id,
                error: "physical window ID unavailable".into(),
            });
        };
        if !current_windows.insert(window_id.clone()) {
            continue;
        }
        match observe_window(window_id, &bundle_id, accessory, window, onscreen, output) {
            Ok(WindowObservation::Observed(observation)) => {
                cache_managed_window(&observation.id, window);
                observed.push(observation);
            }
            Ok(WindowObservation::Ignored) => {}
            Err(error) => return Some(AppObservation::Unavailable { app: id, error }),
        }
    }
    prune_managed_app(&id, &current_windows);

    if id.launched_at == 0 && !observed.is_empty() {
        return Some(AppObservation::Unavailable {
            app: id,
            error: "application launch date is unavailable".into(),
        });
    }

    Some(AppObservation::Complete {
        app: ObservedApplication { id, bundle_id },
        focused,
        windows: observed,
    })
}

pub(super) fn observe_window(
    id: PhysicalWindowId,
    bundle_id: &str,
    accessory: bool,
    window: &AXUIElement,
    onscreen: &HashMap<CGWindowID, i64>,
    output: Rect,
) -> Result<WindowObservation, String> {
    let Some(&layer) = onscreen.get(&id.window_id) else {
        return Ok(WindowObservation::Ignored);
    };
    // Every normal macOS window lives on layer 0 (`kCGNormalWindowLevel`).
    // Always-on-top overlays (e.g. Slack Huddle, PiP, floating panels on
    // layer != 0) must be ignored even when they expose a close or fullscreen
    // button, otherwise tiling fights their floating bounds.
    if layer != 0 {
        return Ok(WindowObservation::Ignored);
    }
    // One round trip for every attribute below; each keeps the result (and
    // error) its own `AXUIElementCopyAttributeValue` would have given.
    let attributes = WindowAttributes::read(window);
    let role = attributes
        .get::<CFString>(WindowAttribute::Role)
        .map_err(|error| format!("AXRole: {error:?}"))?;
    if *role != *CFString::from_static_str("AXWindow") {
        return Ok(WindowObservation::Ignored);
    }
    let subrole = match attributes.get::<CFString>(WindowAttribute::Subrole) {
        Ok(subrole) => match WindowSubrole::parse(&subrole.to_string()) {
            Some(subrole) => subrole,
            None => return Ok(WindowObservation::Ignored),
        },
        Err(AXError::NoValue | AXError::AttributeUnsupported) => {
            return Ok(WindowObservation::Ignored);
        }
        Err(error) => return Err(format!("AXSubrole: {error:?}")),
    };

    if attributes
        .optional_bool(WindowAttribute::Minimized)
        .map_err(|error| format!("AXMinimized: {error:?}"))?
        || attributes
            .optional_bool(WindowAttribute::FullScreen)
            .map_err(|error| format!("AXFullScreen: {error:?}"))?
        || !is_settable(window, "AXPosition")
            .map_err(|error| format!("AXPosition settable: {error:?}"))?
    {
        return Ok(WindowObservation::Ignored);
    }

    let frame = attributes.frame().ok_or("AX frame was unavailable")?;
    if frame.width < MIN_MANAGEABLE_WINDOW_DIMENSION
        || frame.height < MIN_MANAGEABLE_WINDOW_DIMENSION
        || !output.contains_center(frame)
    {
        return Ok(WindowObservation::Ignored);
    }
    let document = attributes
        .get::<CFString>(WindowAttribute::Document)
        .ok()
        .and_then(|document| crate::window_memory::normalize_document(&document.to_string()))
        .map(std::sync::Arc::from);
    let modal = attributes
        .optional_bool(WindowAttribute::Modal)
        .unwrap_or(false);
    let hint = DialogHint {
        file_panel: attributes
            .get::<CFString>(WindowAttribute::Identifier)
            .is_ok_and(|id| is_file_panel_identifier(&id.to_string())),
        cancel_button: attributes
            .get::<AXUIElement>(WindowAttribute::CancelButton)
            .is_ok(),
        default_button: attributes
            .get::<AXUIElement>(WindowAttribute::DefaultButton)
            .is_ok(),
        browser_popup: is_chromium_popup(
            bundle_id,
            attributes
                .get::<AXUIElement>(WindowAttribute::TitleUiElement)
                .is_ok(),
            document.as_deref(),
        ),
    };
    // Standard windows only ask whether `AXCloseButton` exists; dialog and
    // floating subroles also check `AXEnabled` so borderless search bars with
    // disabled standard buttons (Xcode's `Open Quickly`) stay ignored (#705).
    // Likewise, only accessory apps distinguish an enabled fullscreen button
    // from a disabled one; regular apps only check whether it exists.
    let close = match subrole {
        WindowSubrole::Standard => present_button(&attributes, WindowAttribute::CloseButton),
        WindowSubrole::Dialog | WindowSubrole::Floating => {
            title_button(&attributes, WindowAttribute::CloseButton)
        }
    };
    let fullscreen = if accessory {
        title_button(&attributes, WindowAttribute::FullScreenButton)
    } else {
        present_button(&attributes, WindowAttribute::FullScreenButton)
    };
    let mut bar = TitleBar {
        fullscreen,
        zoom: TitleButton::Absent,
        close,
    };
    if is_ignored(accessory, subrole, modal, bar, hint) {
        return Ok(WindowObservation::Ignored);
    }
    if needs_zoom_button(accessory, subrole, modal, bar, hint) {
        bar.zoom = title_button(&attributes, WindowAttribute::ZoomButton);
    }
    let dialog = is_dialog(accessory, subrole, modal, bar, hint);
    let resizable = !dialog
        && is_settable(window, "AXSize").map_err(|error| format!("AXSize settable: {error:?}"))?;
    let title = attributes
        .get::<CFString>(WindowAttribute::Title)
        .ok()
        .map(|title| std::sync::Arc::from(title.to_string()));
    Ok(WindowObservation::Observed(ObservedWindow {
        id,
        frame,
        resizable,
        title,
        document,
    }))
}

fn present_button(attributes: &WindowAttributes<'_>, button: WindowAttribute) -> TitleButton {
    attributes
        .get::<AXUIElement>(button)
        .map_or(TitleButton::Absent, |_| TitleButton::Enabled)
}

fn title_button(attributes: &WindowAttributes<'_>, button: WindowAttribute) -> TitleButton {
    match attributes.get::<AXUIElement>(button) {
        Ok(button) => {
            set_ax_timeout(&button);
            if optional_bool_attribute(&button, "AXEnabled").unwrap_or(false) {
                TitleButton::Enabled
            } else {
                TitleButton::Disabled
            }
        }
        Err(_) => TitleButton::Absent,
    }
}
