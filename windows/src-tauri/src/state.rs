// SPDX-License-Identifier: GPL-3.0-or-later

use crate::answers;
use crate::protocol::{display_name, payload_str, AgentSocketMessage};
use crate::settings::Settings;
use serde::Serialize;
use serde_json::Value;
use std::collections::VecDeque;

#[derive(Debug, Clone, Serialize)]
#[serde(tag = "kind")]
pub enum ActiveCard {
    #[serde(rename = "none")]
    None,
    #[serde(rename = "question")]
    Question(QuestionCard),
    #[serde(rename = "permission")]
    Permission(PermissionCard),
    #[serde(rename = "notice")]
    Notice(NoticeCard),
    #[serde(rename = "history")]
    History { entries: Vec<HistoryEntry> },
    #[serde(rename = "todo")]
    Todo(TodoCard),
}

#[derive(Debug, Clone, Serialize)]
pub struct QuestionCard {
    pub session_id: String,
    pub request_id: String,
    pub question_id: String,
    pub header: String,
    pub question: String,
    pub options: Vec<QuestionOption>,
    pub multi_select: bool,
    pub index: usize,
    pub total: usize,
    pub provider: String,
    pub provider_label: String,
}

#[derive(Debug, Clone, Serialize)]
pub struct QuestionOption {
    pub label: String,
    pub description: String,
}

#[derive(Debug, Clone, Serialize)]
pub struct PermissionCard {
    pub session_id: String,
    pub request_id: String,
    pub title: String,
    pub detail: String,
    pub provider: String,
    pub provider_label: String,
    pub always_label: String,
}

#[derive(Debug, Clone, Serialize)]
pub struct NoticeCard {
    pub title: String,
    pub body: String,
    pub project: String,
    pub provider: String,
    pub provider_label: String,
    pub host_path: String,
    pub host_url: String,
    pub cwd: String,
}

#[derive(Debug, Clone, Serialize)]
pub struct HistoryEntry {
    pub title: String,
    pub body: String,
    pub provider_label: String,
}

#[derive(Debug, Clone, Serialize)]
pub struct TodoCard {
    pub title: String,
    pub items: Vec<TodoItem>,
    pub done: usize,
    pub total: usize,
}

#[derive(Debug, Clone, Serialize)]
pub struct TodoItem {
    pub text: String,
    pub status: String,
}

#[derive(Debug, Clone, Serialize)]
pub struct OverlaySnapshot {
    pub expanded: bool,
    pub pinned: bool,
    pub unread: bool,
    pub card: ActiveCard,
    pub settings: Settings,
}

pub struct AppState {
    pub settings: Settings,
    pub expanded: bool,
    pub pinned: bool,
    pub unread: bool,
    pub card: ActiveCard,
    history: VecDeque<HistoryEntry>,
    pending_questions: VecDeque<QuestionCard>,
    question_queue: Vec<QuestionCard>,
    notice_generation: u64,
}

impl AppState {
    pub fn new(settings: Settings) -> Self {
        Self {
            pinned: settings.pin_by_default,
            settings,
            expanded: false,
            unread: false,
            card: ActiveCard::None,
            history: VecDeque::new(),
            pending_questions: VecDeque::new(),
            question_queue: Vec::new(),
            notice_generation: 0,
        }
    }

    pub fn snapshot(&self) -> OverlaySnapshot {
        OverlaySnapshot {
            expanded: self.expanded,
            pinned: self.pinned,
            unread: self.unread,
            card: self.card.clone(),
            settings: self.settings.clone(),
        }
    }

    pub fn handle_message(&mut self, message: AgentSocketMessage) {
        match message.event.as_str() {
            "question_requested" => {
                if self.settings.question_enabled {
                    self.ingest_question(&message);
                }
            }
            "question_notice" => {
                if self.settings.question_enabled {
                    self.show_notice(&message, "需要你回答一个问题", &payload_str(&message.payload, "question"));
                }
            }
            "question_answered" | "question_timeout" | "session_ended" => {
                if matches!(self.card, ActiveCard::Question(_)) {
                    self.collapse_if_unpinned();
                }
                if message.event == "session_ended" {
                    self.card = ActiveCard::None;
                    self.expanded = self.pinned;
                }
            }
            "permission_requested" => {
                if self.settings.permission_enabled {
                    self.ingest_permission(&message);
                }
            }
            "permission_notice" => {
                if self.settings.permission_enabled {
                    self.show_notice(&message, "需要权限确认", &payload_str(&message.payload, "command"));
                }
            }
            "permission_resolved" | "permission_timeout" => {
                if matches!(self.card, ActiveCard::Permission(_)) {
                    self.collapse_if_unpinned();
                }
            }
            "turn_finished" => {
                if self.settings.turn_notify_enabled {
                    let body = payload_str(&message.payload, "summary");
                    let title = if body.is_empty() {
                        format!("{} 回复完成", label_for(&message))
                    } else {
                        body.clone()
                    };
                    self.show_notice(&message, &title, &body);
                }
            }
            "failure_notice" => self.show_notice(&message, "这一轮没有完成", &payload_str(&message.payload, "message")),
            "subagent_finished" => self.show_notice(&message, "子任务完成", &payload_str(&message.payload, "summary")),
            "review_notice" => self.show_notice(&message, "有内容待你处理", &payload_str(&message.payload, "message")),
            "compact_notice" => self.show_notice(&message, "上下文压缩", &payload_str(&message.payload, "message")),
            "todo_updated" | "todo_item_updated" => self.ingest_todo(&message),
            "todo_cleared" => {
                if matches!(self.card, ActiveCard::Todo(_)) {
                    self.card = ActiveCard::None;
                    self.collapse_if_unpinned();
                }
            }
            "activity" => self.show_history(),
            _ => {}
        }
    }

    pub fn toggle_expand(&mut self) {
        if self.expanded {
            if !self.pinned {
                self.expanded = false;
            }
        } else if matches!(self.card, ActiveCard::None) {
            self.show_history();
        } else {
            self.expanded = true;
            self.unread = false;
        }
    }

    pub fn toggle_pin(&mut self) {
        self.pinned = !self.pinned;
        self.settings.pin_by_default = self.pinned;
        let _ = self.settings.save();
        if self.pinned {
            self.expanded = true;
        }
    }

    pub fn collapse_if_unpinned(&mut self) {
        if !self.pinned {
            self.expanded = false;
        }
    }

    pub fn show_history(&mut self) {
        self.card = ActiveCard::History {
            entries: self.history.iter().cloned().collect(),
        };
        self.expanded = true;
        self.unread = false;
    }

    pub fn answer_question(&mut self, index: i64, custom: Option<String>, selected: Vec<i64>) {
        let ActiveCard::Question(card) = self.card.clone() else {
            return;
        };
        let (answer_index, label, indices) = if let Some(text) = custom {
            (-2, text, Vec::new())
        } else if card.multi_select {
            let labels: Vec<String> = selected
                .iter()
                .filter_map(|i| card.options.get(*i as usize).map(|o| o.label.clone()))
                .collect();
            (-3, labels.join("、"), selected)
        } else {
            let label = card
                .options
                .get(index as usize)
                .map(|o| o.label.clone())
                .unwrap_or_default();
            (index, label, vec![index])
        };
        let _ = answers::write_question_answer(
            &card.session_id,
            &card.question_id,
            &card.request_id,
            answer_index,
            &label,
            &indices,
        );
        if let Some(next) = self.question_queue.get(card.index + 1).cloned() {
            self.card = ActiveCard::Question(next);
            self.expanded = true;
        } else {
            self.question_queue.clear();
            self.card = ActiveCard::None;
            self.collapse_if_unpinned();
            if let Some(pending) = self.pending_questions.pop_front() {
                self.card = ActiveCard::Question(pending);
                self.expanded = true;
            }
        }
    }

    pub fn answer_permission(&mut self, decision: &str) {
        let ActiveCard::Permission(card) = self.card.clone() else {
            return;
        };
        let (index, label) = match decision {
            "once" => (0, "允许"),
            "always" => (1, card.always_label.as_str()),
            _ => (2, "拒绝"),
        };
        let _ = answers::write_permission(&card.session_id, &card.request_id, decision, index, label);
        self.card = ActiveCard::None;
        self.collapse_if_unpinned();
    }

    fn ingest_question(&mut self, message: &AgentSocketMessage) {
        let payload = message.payload.clone().unwrap_or(Value::Null);
        let request_id = payload
            .get("request_id")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string();
        let questions = payload
            .get("questions")
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default();
        let mut cards = Vec::new();
        for (i, raw) in questions.iter().enumerate() {
            let options = raw
                .get("options")
                .and_then(|v| v.as_array())
                .map(|arr| {
                    arr.iter()
                        .map(|opt| {
                            if let Some(label) = opt.as_str() {
                                QuestionOption {
                                    label: label.to_string(),
                                    description: String::new(),
                                }
                            } else {
                                QuestionOption {
                                    label: opt.get("label").and_then(|v| v.as_str()).unwrap_or("").to_string(),
                                    description: opt
                                        .get("description")
                                        .and_then(|v| v.as_str())
                                        .unwrap_or("")
                                        .to_string(),
                                }
                            }
                        })
                        .collect()
                })
                .unwrap_or_default();
            cards.push(QuestionCard {
                session_id: message.session_id.clone(),
                request_id: request_id.clone(),
                question_id: raw
                    .get("id")
                    .and_then(|v| v.as_str())
                    .unwrap_or("q1")
                    .to_string(),
                header: raw
                    .get("header")
                    .and_then(|v| v.as_str())
                    .unwrap_or("提问")
                    .to_string(),
                question: raw
                    .get("question")
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string(),
                options,
                multi_select: raw
                    .get("multiSelect")
                    .or_else(|| raw.get("multi_select"))
                    .and_then(|v| v.as_bool())
                    .unwrap_or(false),
                index: i,
                total: questions.len().max(1),
                provider: message.resolved_provider(),
                provider_label: label_for(message),
            });
        }
        if cards.is_empty() {
            return;
        }
        if matches!(self.card, ActiveCard::Question(_)) {
            self.pending_questions.push_back(cards[0].clone());
            return;
        }
        self.question_queue = cards.clone();
        self.card = ActiveCard::Question(cards[0].clone());
        self.expanded = true;
        self.unread = false;
    }

    fn ingest_permission(&mut self, message: &AgentSocketMessage) {
        let payload = message.payload.clone().unwrap_or(Value::Null);
        let request_id = payload
            .get("request_id")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string();
        if request_id.is_empty() {
            return;
        }
        let detail = payload
            .get("resources")
            .and_then(|v| v.as_array())
            .and_then(|arr| arr.first())
            .and_then(|v| v.as_str())
            .map(|s| s.to_string())
            .or_else(|| {
                payload
                    .get("tool_input")
                    .and_then(|v| v.get("command"))
                    .and_then(|v| v.as_str())
                    .map(|s| s.to_string())
            })
            .unwrap_or_default();
        let provider = message.resolved_provider();
        let always = if provider.contains("qoder") {
            "始终允许"
        } else {
            "本会话允许"
        };
        self.card = ActiveCard::Permission(PermissionCard {
            session_id: message.session_id.clone(),
            request_id,
            title: "权限审批".into(),
            detail,
            provider: provider.clone(),
            provider_label: label_for(message),
            always_label: always.into(),
        });
        self.expanded = true;
    }

    fn ingest_todo(&mut self, message: &AgentSocketMessage) {
        let payload = message.payload.clone().unwrap_or(Value::Null);
        let raw_items = payload
            .get("todos")
            .or_else(|| payload.get("items"))
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default();
        let items: Vec<TodoItem> = raw_items
            .iter()
            .map(|item| TodoItem {
                text: item
                    .get("content")
                    .or_else(|| item.get("text"))
                    .or_else(|| item.get("title"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string(),
                status: item
                    .get("status")
                    .and_then(|v| v.as_str())
                    .unwrap_or("pending")
                    .to_string(),
            })
            .collect();
        let done = items
            .iter()
            .filter(|i| i.status == "completed" || i.status == "done")
            .count();
        self.card = ActiveCard::Todo(TodoCard {
            title: format!("{} 待办", label_for(message)),
            total: items.len(),
            done,
            items,
        });
        self.expanded = true;
    }

    fn show_notice(&mut self, message: &AgentSocketMessage, title: &str, body: &str) {
        let project = message
            .cwd
            .as_deref()
            .and_then(|cwd| std::path::Path::new(cwd).file_name())
            .and_then(|n| n.to_str())
            .unwrap_or("")
            .to_string();
        let notice = NoticeCard {
            title: title.to_string(),
            body: body.to_string(),
            project,
            provider: message.resolved_provider(),
            provider_label: label_for(message),
            host_path: message.host_path(),
            host_url: message.host_url(),
            cwd: message.cwd.clone().unwrap_or_default(),
        };
        self.history.push_front(HistoryEntry {
            title: notice.title.clone(),
            body: notice.body.clone(),
            provider_label: notice.provider_label.clone(),
        });
        while self.history.len() > 5 {
            self.history.pop_back();
        }
        if !matches!(self.card, ActiveCard::Question(_) | ActiveCard::Permission(_)) {
            self.card = ActiveCard::Notice(notice);
            self.expanded = true;
            self.unread = false;
            self.notice_generation = self.notice_generation.wrapping_add(1);
        } else {
            self.unread = true;
        }
    }

    pub fn notice_token(&self) -> Option<(u64, f64)> {
        if self.pinned {
            return None;
        }
        if matches!(self.card, ActiveCard::Notice(_)) {
            Some((self.notice_generation, self.settings.notify_banner_duration))
        } else {
            None
        }
    }

    pub fn collapse_notice_if(&mut self, generation: u64) -> bool {
        if self.pinned || self.notice_generation != generation {
            return false;
        }
        if matches!(self.card, ActiveCard::Notice(_)) {
            self.expanded = false;
            true
        } else {
            false
        }
    }
}

fn label_for(message: &AgentSocketMessage) -> String {
    let provider = message.resolved_provider();
    let named = display_name(&provider);
    if named.is_empty() {
        let host = message.host_name();
        if host.is_empty() {
            provider
        } else {
            host
        }
    } else {
        named.to_string()
    }
}
