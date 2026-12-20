use crate::{
    db,
    models::{Host, HostSummary, PingResult},
    AppState,
};

#[tauri::command(rename_all = "camelCase")]
pub fn add_host(
    state: tauri::State<AppState>,
    target: String,
    label: Option<String>,
    interval_seconds: i64,
) -> Result<Host, String> {
    let target = normalize_target(&target)?;
    let interval_seconds = normalize_interval(interval_seconds)?;
    let label = label.and_then(|value| {
        let trimmed = value.trim().to_string();
        (!trimmed.is_empty()).then_some(trimmed)
    });
    let conn = db::open_connection(&state.db_path)?;
    let value = db::add_host(&conn, target, label, interval_seconds)?;
    state
        .scheduler
        .send(crate::scheduler::Message::Changed)
        .map_err(|_| "Scheduler stopped".to_string())?;
    Ok(value)
}

#[tauri::command(rename_all = "camelCase")]
pub fn delete_host(state: tauri::State<AppState>, host_id: i64) -> Result<(), String> {
    let conn = db::open_connection(&state.db_path)?;
    let value = db::delete_host(&conn, host_id)?;
    state
        .scheduler
        .send(crate::scheduler::Message::Changed)
        .map_err(|_| "Scheduler stopped".to_string())?;
    Ok(value)
}

#[tauri::command(rename_all = "camelCase")]
pub fn update_host_interval(
    state: tauri::State<AppState>,
    host_id: i64,
    interval_seconds: i64,
) -> Result<(), String> {
    let interval_seconds = normalize_interval(interval_seconds)?;
    let conn = db::open_connection(&state.db_path)?;
    let value = db::update_host_interval(&conn, host_id, interval_seconds)?;
    state
        .scheduler
        .send(crate::scheduler::Message::Changed)
        .map_err(|_| "Scheduler stopped".to_string())?;
    Ok(value)
}

#[tauri::command(rename_all = "camelCase")]
pub async fn list_hosts(
    state: tauri::State<AppState>,
    window_minutes: i64,
) -> Result<Vec<HostSummary>, String> {
    let path = state.db_path.clone();
    tokio::task::spawn_blocking(move || {
        let conn = db::open_connection(&path)?;
        db::summarize_hosts(&conn, window_minutes)
    })
    .await
    .map_err(|e| e.to_string())?
}

#[tauri::command(rename_all = "camelCase")]
pub async fn get_history(
    state: tauri::State<AppState>,
    host_id: i64,
    window_minutes: i64,
) -> Result<Vec<PingResult>, String> {
    let path = state.db_path.clone();
    tokio::task::spawn_blocking(move || {
        let conn = db::open_connection(&path)?;
        db::get_history(&conn, host_id, window_minutes)
    })
    .await
    .map_err(|e| e.to_string())?
}

fn normalize_target(target: &str) -> Result<String, String> {
    let target = target.trim().to_lowercase();
    if target.is_empty() {
        return Err("Target is required".to_string());
    }
    if target.len() > 253 {
        return Err("Target is too long".to_string());
    }
    if let Ok(ip) = target.parse::<std::net::IpAddr>() {
        return Ok(ip.to_string());
    }
    let name = target.strip_suffix('.').unwrap_or(&target);
    if name.bytes().any(|c| c.is_ascii_alphabetic())
        && name.split('.').all(|part| {
            (1..=63).contains(&part.len())
                && !part.starts_with('-')
                && !part.ends_with('-')
                && part.bytes().all(|c| c.is_ascii_alphanumeric() || c == b'-')
        })
    {
        Ok(target)
    } else {
        Err("Use a hostname, IPv4 address, or IPv6 address".to_string())
    }
}

fn normalize_interval(interval_seconds: i64) -> Result<i64, String> {
    match interval_seconds {
        1 | 2 | 5 | 10 => Ok(interval_seconds),
        _ => Err("Interval must be 1, 2, 5, or 10 seconds".to_string()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn validates_targets() {
        for raw in [
            "-t",
            "foo..bar",
            "abc:123",
            "999.0.0.1",
            "https://example.com",
            ":::",
        ] {
            assert!(normalize_target(raw).is_err());
        }
        assert_eq!(normalize_target(" LOCALHOST ").unwrap(), "localhost");
        assert_eq!(normalize_target("0:0:0:0:0:0:0:1").unwrap(), "::1");
        assert_eq!(normalize_target("127.0.0.1").unwrap(), "127.0.0.1");
    }
}
