// SPDX-License-Identifier: GPL-3.0-or-later

use crate::paths;
use serde_json::{json, Value};
use std::fs;
use std::path::PathBuf;

pub fn question_path(session_id: &str, question_id: &str, request_id: &str) -> PathBuf {
    let name = if request_id.is_empty() {
        format!("{session_id}_{question_id}.json")
    } else {
        format!("{session_id}_{request_id}_{question_id}.json")
    };
    paths::answer_dir().join(name)
}

pub fn permission_path(session_id: &str, request_id: &str) -> PathBuf {
    paths::answer_dir().join(format!("{session_id}_perm-{request_id}.json"))
}

pub fn write_question_answer(
    session_id: &str,
    question_id: &str,
    request_id: &str,
    answer_index: i64,
    answer_label: &str,
    answer_indices: &[i64],
) -> std::io::Result<()> {
    let mut body = json!({
        "answer_index": answer_index,
        "answer_label": answer_label,
        "timestamp": chrono::Utc::now().to_rfc3339(),
    });
    if !answer_indices.is_empty() {
        body["answer_indices"] = json!(answer_indices);
    }
    if !request_id.is_empty() {
        body["request_id"] = json!(request_id);
    }
    write_json(&question_path(session_id, question_id, request_id), &body)
}

pub fn write_permission(
    session_id: &str,
    request_id: &str,
    decision: &str,
    answer_index: i64,
    label: &str,
) -> std::io::Result<()> {
    let body = json!({
        "answer_index": answer_index,
        "answer_label": label,
        "timestamp": chrono::Utc::now().to_rfc3339(),
        "decision": decision,
        "message": "",
    });
    write_json(&permission_path(session_id, request_id), &body)
}

fn write_json(path: &PathBuf, body: &Value) -> std::io::Result<()> {
    fs::create_dir_all(paths::answer_dir())?;
    let tmp = path.with_extension("json.tmp");
    fs::write(&tmp, serde_json::to_vec_pretty(body).unwrap_or_default())?;
    fs::rename(tmp, path)?;
    Ok(())
}
