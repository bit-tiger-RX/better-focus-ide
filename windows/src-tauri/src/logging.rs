// SPDX-License-Identifier: GPL-3.0-or-later

use crate::paths;
use std::fs::OpenOptions;
use std::io::Write;
use std::sync::Mutex;

static LOCK: Mutex<()> = Mutex::new(());

pub fn info(topic: &str, message: &str) {
    write_line("info", topic, message);
}

pub fn error(topic: &str, message: &str) {
    write_line("error", topic, message);
}

fn write_line(level: &str, topic: &str, message: &str) {
    let _guard = LOCK.lock().ok();
    let _ = paths::ensure_data_dirs();
    let line = format!(
        "{} [{}] {}: {}\n",
        chrono::Local::now().format("%Y-%m-%dT%H:%M:%S"),
        level,
        topic,
        message
    );
    eprint!("{line}");
    if let Ok(mut file) = OpenOptions::new()
        .create(true)
        .append(true)
        .open(paths::log_path())
    {
        let _ = file.write_all(line.as_bytes());
    }
}
