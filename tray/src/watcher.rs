//! Keeps the tray registered with the StatusNotifierWatcher (KDE, Maprisma Shell, COSMIC's
//! status area): once at start, and again whenever a watcher appears or is replaced (a panel
//! restart). The bus tells us through NameOwnerChanged, so nothing is asked every few seconds.
use futures_util::StreamExt;
use std::time::Duration;

const WATCHER: &str = "org.kde.StatusNotifierWatcher";

async fn register(connection: &zbus::Connection, owner: &str, item: &str) -> bool {
    let Ok(proxy) = zbus::Proxy::new(connection, owner, "/StatusNotifierWatcher", WATCHER).await else {
        return false;
    };
    proxy.call::<_, _, ()>("RegisterStatusNotifierItem", &(item,)).await.is_ok()
}

/// A watcher that has just taken its name may not answer yet: try a few times.
async fn register_soon(connection: &zbus::Connection, owner: &str, item: &str) -> bool {
    for wait in [0, 1, 2, 4] {
        tokio::time::sleep(Duration::from_secs(wait)).await;
        if register(connection, owner, item).await {
            return true;
        }
    }
    false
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
    if let Ok(owner) = dbus.get_name_owner(WATCHER.try_into().ok()?).await {
        register_soon(connection, owner.as_str(), item).await;
    }
    while let Some(signal) = changes.next().await {
        let Ok(args) = signal.args() else { continue };
        if let Some(owner) = args.new_owner().as_ref() {
            register_soon(connection, owner.as_str(), item).await;
        }
    }
    None
}
