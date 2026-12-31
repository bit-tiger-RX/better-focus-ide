// SPDX-License-Identifier: GPL-3.0-or-later

use crate::logging;
use crate::paths;
use crate::protocol::{parse_line, AgentSocketMessage};
use fs2::FileExt;
use std::fs::{File, OpenOptions};
use std::io::{BufRead, BufReader};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::thread;
use std::time::Duration;

#[cfg(unix)]
use std::os::unix::net::{UnixListener, UnixStream};
#[cfg(windows)]
use uds_windows::{UnixListener, UnixStream};

pub enum StartOutcome {
    Started,
    AlreadyRunning,
    Failed(String),
}

pub struct SocketServer {
    running: Arc<AtomicBool>,
    lock_file: Option<File>,
}

impl SocketServer {
    pub fn new() -> Self {
        Self {
            running: Arc::new(AtomicBool::new(false)),
            lock_file: None,
        }
    }

    pub fn start<F>(&mut self, on_message: F) -> StartOutcome
    where
        F: Fn(AgentSocketMessage) + Send + Sync + 'static,
    {
        if let Err(err) = paths::ensure_data_dirs() {
            return StartOutcome::Failed(err.to_string());
        }
        match acquire_lock() {
            Ok(file) => self.lock_file = Some(file),
            Err(_) => return StartOutcome::AlreadyRunning,
        }
        if probe_alive() {
            self.lock_file = None;
            return StartOutcome::AlreadyRunning;
        }
        let socket_path = paths::socket_path();
        if socket_path.exists() {
            let _ = std::fs::remove_file(&socket_path);
        }
        let listener = match UnixListener::bind(&socket_path) {
            Ok(listener) => listener,
            Err(err) => {
                self.lock_file = None;
                return StartOutcome::Failed(err.to_string());
            }
        };
        let _ = listener.set_nonblocking(true);
        self.running.store(true, Ordering::SeqCst);
        let running = self.running.clone();
        let callback = Arc::new(on_message);
        thread::spawn(move || {
            logging::info(
                "socket",
                &format!("listening on {}", paths::socket_path().display()),
            );
            while running.load(Ordering::SeqCst) {
                match listener.accept() {
                    Ok((stream, _)) => {
                        let cb = callback.clone();
                        thread::spawn(move || handle_client(stream, cb));
                    }
                    Err(err) if err.kind() == std::io::ErrorKind::WouldBlock => {
                        thread::sleep(Duration::from_millis(40));
                    }
                    Err(err) => {
                        logging::error("socket", &format!("accept failed: {err}"));
                        thread::sleep(Duration::from_millis(80));
                    }
                }
            }
        });
        StartOutcome::Started
    }

    pub fn stop(&mut self) {
        self.running.store(false, Ordering::SeqCst);
        let _ = std::fs::remove_file(paths::socket_path());
        self.lock_file = None;
    }
}

fn acquire_lock() -> std::io::Result<File> {
    let file = OpenOptions::new()
        .create(true)
        .write(true)
        .open(paths::lock_path())?;
    file.try_lock_exclusive()?;
    Ok(file)
}

fn probe_alive() -> bool {
    UnixStream::connect(paths::socket_path()).is_ok()
}

fn handle_client<F>(stream: UnixStream, callback: Arc<F>)
where
    F: Fn(AgentSocketMessage) + Send + Sync,
{
    let _ = stream.set_nonblocking(false);
    let reader = BufReader::new(stream);
    for line in reader.lines() {
        let Ok(line) = line else { break };
        if let Some(message) = parse_line(&line) {
            logging::info(
                "socket",
                &format!(
                    "event={} provider={} session={}",
                    message.event, message.provider, message.session_id
                ),
            );
            callback(message);
        }
    }
}
