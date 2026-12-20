use crate::{
    db,
    models::{Host, PingEvent, PingSample},
    ping::Probe,
};
use std::{
    collections::HashMap,
    sync::{mpsc, Arc},
    time::{Duration, Instant},
};
use tauri::{AppHandle, Emitter};
use tokio::{sync::Semaphore, time};

pub enum Message {
    Changed,
    Completed(Host, PingSample, String),
}

// Keep SQLite writes and housekeeping on one thread, off the async runtime.
pub fn start(app: AppHandle, conn: rusqlite::Connection) -> std::io::Result<mpsc::Sender<Message>> {
    let (tx, rx) = mpsc::channel();
    let channel = tx.clone();
    std::thread::Builder::new()
        .name("sample-writer".into())
        .spawn(move || {
            let permits = Arc::new(Semaphore::new(16));
            let mut jobs = HashMap::<i64, (i64, tauri::async_runtime::JoinHandle<()>)>::new();
            let mut cleanup = Instant::now();
            let mut reload = true;
            loop {
                if reload {
                    match db::get_enabled_hosts(&conn) {
                        Ok(hosts) => {
                            jobs.retain(|id, (interval, job)| {
                                let keep = hosts
                                    .iter()
                                    .any(|h| h.id == *id && h.interval_seconds == *interval);
                                if !keep {
                                    job.abort();
                                }
                                keep
                            });
                            for host in hosts {
                                jobs.entry(host.id).or_insert_with(|| {
                                    let job = tauri::async_runtime::spawn(monitor(
                                        host.clone(),
                                        permits.clone(),
                                        channel.clone(),
                                    ));
                                    (host.interval_seconds, job)
                                });
                            }
                            reload = false;
                        }
                        Err(err) => log::error!("Cannot read targets: {err}"),
                    }
                }
                if Instant::now() >= cleanup {
                    if let Err(err) = db::prune_history(&conn) {
                        log::error!("History cleanup: {err}");
                    }
                    cleanup = Instant::now() + Duration::from_secs(300);
                }
                let wait = if reload {
                    Duration::from_secs(2)
                } else {
                    cleanup.saturating_duration_since(Instant::now())
                };
                match rx.recv_timeout(wait) {
                    Ok(Message::Changed) => reload = true,
                    Ok(Message::Completed(host, sample, stamp)) => {
                        match db::insert_ping_result(&conn, &host, &sample, stamp) {
                            Ok(Some(result)) => {
                                if !sample.success || sample.latency_ms.unwrap_or_default() >= 250.0
                                {
                                    log::warn!("{}: {:?}", host.target, sample);
                                }
                                if let Err(err) = app.emit("ping_result", PingEvent { result }) {
                                    log::error!("Sample event: {err}");
                                }
                            }
                            Ok(None) => {} // Deleted while the probe was in flight.
                            Err(err) => {
                                log::error!("Cannot save sample for {}: {err}", host.target)
                            }
                        }
                    }
                    Err(mpsc::RecvTimeoutError::Timeout) => {}
                    Err(mpsc::RecvTimeoutError::Disconnected) => break,
                }
            }
        })?;
    Ok(tx)
}

async fn monitor(host: Host, permits: Arc<Semaphore>, tx: mpsc::Sender<Message>) {
    let mut probe = Probe::default();
    let period = Duration::from_secs(host.interval_seconds.clamp(1, 10) as u64);
    loop {
        let Ok(permit) = permits.clone().acquire_owned().await else {
            return;
        };
        let deadline = time::Instant::now() + period;
        let target = host.target.clone();
        let outcome = tokio::task::spawn_blocking(move || {
            let _permit = permit;
            let sample = probe.run(&target);
            (probe, sample, chrono::Utc::now().to_rfc3339())
        })
        .await;
        match outcome {
            Ok((next, sample, stamp)) => {
                probe = next;
                if tx
                    .send(Message::Completed(host.clone(), sample, stamp))
                    .is_err()
                {
                    return;
                }
            }
            Err(err) => {
                log::error!("Probe failed: {err}");
                probe = Probe::default();
            }
        }
        // One in-flight request per loop. Never replay missed ticks after sleep.
        time::sleep_until(deadline).await;
    }
}
