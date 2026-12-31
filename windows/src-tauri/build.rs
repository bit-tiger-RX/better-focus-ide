// SPDX-License-Identifier: GPL-3.0-or-later

use std::fs;
use std::path::Path;

fn main() {
    copy_hooks();
    tauri_build::build();
}

fn copy_hooks() {
    let src = Path::new("../hooks");
    let dst = Path::new("resources/hooks");
    let _ = fs::create_dir_all(dst);
    println!("cargo:rerun-if-changed=../hooks");
    let Ok(entries) = fs::read_dir(src) else {
        return;
    };
    for entry in entries.flatten() {
        let path = entry.path();
        if path.is_file() {
            let _ = fs::copy(&path, dst.join(entry.file_name()));
            println!("cargo:rerun-if-changed={}", path.display());
        }
    }
}
