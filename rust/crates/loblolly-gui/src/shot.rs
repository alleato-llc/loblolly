//! `LOBLOLLY_SHOT=out.png loblolly-gui plan.json`: the running app saves a picture
//! of its own window and quits. For seeing what a real window shows, which the
//! tests' renderer cannot vouch for. With `LOBLOLLY_SHOT_RUN=1` it first runs the
//! query in the editor.

use iced::window::Screenshot;
use std::path::{Path, PathBuf};
use std::time::Duration;

/// For the window to open and a plan to arrive.
pub const WAIT: Duration = Duration::from_secs(4);

pub fn path() -> Option<PathBuf> {
    std::env::var_os("LOBLOLLY_SHOT").map(PathBuf::from)
}

pub fn runs_query() -> bool {
    std::env::var_os("LOBLOLLY_SHOT_RUN").is_some()
}

pub fn save(path: &Path, shot: &Screenshot) -> Result<(), String> {
    let file = std::fs::File::create(path).map_err(|error| error.to_string())?;
    let mut encoder = png::Encoder::new(file, shot.size.width, shot.size.height);
    encoder.set_color(png::ColorType::Rgba);
    encoder.set_depth(png::BitDepth::Eight);
    let mut writer = encoder.write_header().map_err(|error| error.to_string())?;
    writer
        .write_image_data(&shot.rgba)
        .map_err(|error| error.to_string())
}
