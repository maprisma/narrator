//! Keeps the tray registered with the StatusNotifierWatcher (KDE, Maprisma Shell, COSMIC's
//! status area): once at start, and again whenever a watcher appears or is replaced (a panel
//! restart). The bus tells us through NameOwnerChanged, so nothing is asked every few seconds.
//! A watcher that does not take the registration (still starting, a passing error) is asked
//! again after 1, 2, 4 … at most 30 s for as long as it owns the name. One try waits at most
//! [REGISTER_TIMEOUT] (the session connection has no method timeout of its own), and a new owner
//! cancels a try that is still waiting, so a stalled watcher never holds the tray up.
use futures_util::StreamExt;
use std::time::Duration;

const WATCHER: &str = "org.kde.StatusNotifierWatcher";
/// The longest wait between two tries at the same watcher.
const MAX_WAIT: u64 = 30;
/// How long one try waits for the watcher's answer.
const REGISTER_TIMEOUT: Duration = Duration::from_secs(5);

async fn register(connection: &zbus::Connection, owner: &str, item: &str) -> bool {
    let Ok(proxy) = zbus::Proxy::new(connection, owner, "/StatusNotifierWatcher", WATCHER).await else {
        return false;
    };
    proxy.call::<_, _, ()>("RegisterStatusNotifierItem", &(item,)).await.is_ok()
}

/// Seconds before the next try after a failed one: 1, 2, 4 … capped at [MAX_WAIT].
fn next_wait(wait: u64) -> u64 {
    if wait == 0 { 1 } else { (wait * 2).min(MAX_WAIT) }
}

/// Registers `item` (a bus name or unique name) with every watcher that shows up. Runs forever.
pub async fn keep_registered(connection: zbus::Connection, item: String) {
    loop {
        follow(&connection, &item).await;
        // Only when the bus itself failed us: start over in a while.
        tokio::time::sleep(Duration::from_secs(5)).await;
    }
}

async fn follow(connection: &zbus::Connection, item: &str) -> Option<()> {
    let dbus = zbus::fdo::DBusProxy::builder(connection)
        .cache_properties(zbus::proxy::CacheProperties::No)
        .build()
        .await
        .ok()?;
    // Listen first, so a watcher that appears during the first look is not missed.
    let mut changes = dbus.receive_name_owner_changed_with_args(&[(0, WATCHER)]).await.ok()?;
    let mut owner = dbus.get_name_owner(WATCHER.try_into().ok()?).await.ok().map(|o| o.to_string());
    let mut registered = false;
    let mut wait = 0;
    loop {
        // The next try at the current owner (after `wait` s), raced against owner changes below.
        let target = owner.clone().filter(|_| !registered);
        let attempt = async move {
            let Some(target) = target else {
                return std::future::pending::<bool>().await;
            };
            tokio::time::sleep(Duration::from_secs(wait)).await;
            tokio::time::timeout(REGISTER_TIMEOUT, register(connection, &target, item)).await.unwrap_or(false)
        };
        tokio::select! {
            signal = changes.next() => {
                // A new owner (or none): register with it from the start.
                if let Ok(args) = signal?.args() {
                    owner = args.new_owner().as_ref().map(|o| o.to_string());
                    registered = false;
                    wait = 0;
                }
            }
            ok = attempt => {
                registered = ok;
                wait = if ok { 0 } else { next_wait(wait) };
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn retries_back_off_to_half_a_minute() {
        let mut wait = 0;
        let waits: Vec<u64> = (0..8).map(|_| {
            wait = next_wait(wait);
            wait
        }).collect();
        assert_eq!(waits, [1, 2, 4, 8, 16, 30, 30, 30]);
    }
}
