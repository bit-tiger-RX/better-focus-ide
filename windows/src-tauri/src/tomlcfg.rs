// SPDX-License-Identifier: GPL-3.0-or-later

pub const BEGIN: &str = "# >>> betterfocus (managed block, do not edit) >>>";
pub const END: &str = "# <<< betterfocus <<<";

pub fn block(lines: &[String]) -> String {
    let mut out = String::from(BEGIN);
    out.push('\n');
    for line in lines {
        out.push_str(line);
        out.push('\n');
    }
    out.push_str(END);
    out.push('\n');
    out
}

pub fn applying(block: &str, text: &str) -> String {
    if let Some((start, end)) = existing_range(text) {
        let mut out = String::new();
        out.push_str(&text[..start]);
        out.push_str(block);
        out.push_str(&text[end..]);
        return out;
    }
    let mut out = text.to_string();
    if !out.is_empty() && !out.ends_with('\n') {
        out.push('\n');
    }
    if !out.is_empty() {
        out.push('\n');
    }
    out.push_str(block);
    out
}

pub fn removing(text: &str) -> String {
    let Some((start, end)) = existing_range(text) else {
        return text.to_string();
    };
    let mut out = String::new();
    out.push_str(&text[..start]);
    out.push_str(&text[end..]);
    while out.contains("\n\n\n") {
        out = out.replace("\n\n\n", "\n\n");
    }
    out
}

pub fn has_block(text: &str) -> bool {
    existing_range(text).is_some()
}

pub fn has_key_outside_block(key: &str, text: &str) -> bool {
    let stripped = removing(text);
    stripped.lines().any(|line| {
        let trimmed = line.trim();
        trimmed.starts_with(key) && trimmed[key.len()..].trim_start().starts_with('=')
    })
}

fn existing_range(text: &str) -> Option<(usize, usize)> {
    let start = text.find(BEGIN)?;
    let end_marker = text[start..].find(END)? + start;
    let mut end = end_marker + END.len();
    if text[end..].starts_with('\n') {
        end += 1;
    }
    Some((start, end))
}
