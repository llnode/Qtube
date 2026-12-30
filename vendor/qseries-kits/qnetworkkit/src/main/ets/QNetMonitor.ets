// @qseries/qnetworkkit — HarmonyOS Network Connectivity Tier & VPN/NetChange Monitor.
// Only resets QHttpPool when netId, VPN state, or bearer class actually changes (avoids RSSI churn aborts).

import { connection } from '@kit.NetworkKit';
import { QHttpPool } from './QHttpPool';

export type QNetworkTier = 'wifi' | 'cellular-fast' | 'cellular-slow' | 'offline' | 'default';

export interface QNetworkStatus {
  connected: boolean;
  tier: QNetworkTier;
  isMetered: boolean;
  hasVpn: boolean;
  netId: number;
}

export type QNetworkChangeListener = (status: QNetworkStatus) => void;

export class QNetMonitor {
  private static netConn?: connection.NetConnection;
  private static listeners: Set<QNetworkChangeListener> = new Set();
  private static resetHttpPoolOnChange: boolean = true;
  private static started: boolean = false;
  private static lastRouteKey: string = '';

  static getStatus(): QNetworkStatus {
    try {
      const net = connection.getDefaultNetSync();
      if (!net || net.netId <= 0) {
        return { connected: false, tier: 'offline', isMetered: false, hasVpn: false, netId: 0 };
      }
      const caps = connection.getNetCapabilitiesSync(net);
      const bearers = caps?.bearerTypes ?? [];
      const netCaps = caps?.networkCap ?? [];
      const downKbps = typeof caps?.linkDownBandwidthKbps === 'number' ? caps.linkDownBandwidthKbps : 0;

      const isWifi = bearers.includes(connection.NetBearType.BEARER_WIFI) ||
        bearers.includes(connection.NetBearType.BEARER_ETHERNET);
      const isCellular = bearers.includes(connection.NetBearType.BEARER_CELLULAR);
      const hasVpn = bearers.includes(connection.NetBearType.BEARER_VPN);
      const isUnmetered = netCaps.includes(connection.NetCap.NET_CAPABILITY_NOT_METERED);

      let tier: QNetworkTier = 'default';
      if (isWifi || (isUnmetered && !isCellular)) {
        tier = 'wifi';
      } else if (isCellular && downKbps > 0 && downKbps < 20000) {
        tier = 'cellular-slow';
      } else if (isCellular) {
        tier = 'cellular-fast';
      }

      return {
        connected: true,
        tier,
        isMetered: !isUnmetered && isCellular,
        hasVpn,
        netId: net.netId
      };
    } catch (_) {
      return { connected: true, tier: 'default', isMetered: false, hasVpn: false, netId: 0 };
    }
  }

  private static routeKeyFor(status: QNetworkStatus): string {
    const bearerClass = status.tier === 'wifi' ? 'wifi' : (status.tier === 'offline' ? 'offline' : 'cell');
    return `${status.connected ? 1 : 0}|${status.netId}|${status.hasVpn ? 1 : 0}|${bearerClass}`;
  }

  static start(autoResetHttpPool: boolean = true): void {
    QNetMonitor.resetHttpPoolOnChange = autoResetHttpPool;
    if (QNetMonitor.started) {
      return;
    }
    QNetMonitor.started = true;
    QNetMonitor.lastRouteKey = QNetMonitor.routeKeyFor(QNetMonitor.getStatus());
    try {
      const conn = connection.createNetConnection();
      QNetMonitor.netConn = conn;
      const notify = (forceReset: boolean): void => {
        const status = QNetMonitor.getStatus();
        const nextRouteKey = QNetMonitor.routeKeyFor(status);
        const routeChanged = nextRouteKey !== QNetMonitor.lastRouteKey;
        QNetMonitor.lastRouteKey = nextRouteKey;
        if (QNetMonitor.resetHttpPoolOnChange && (forceReset || routeChanged)) {
          QHttpPool.resetAll();
        }
        QNetMonitor.listeners.forEach((fn: QNetworkChangeListener) => {
          try {
            fn(status);
          } catch (_) {}
        });
      };
      conn.on('netAvailable', () => notify(true));
      conn.on('netLost', () => notify(true));
      conn.on('netUnavailable', () => notify(true));
      conn.on('netCapabilitiesChange', () => notify(false));
      conn.register((err: Object) => {
        if (err) {
          QNetMonitor.started = false;
          if (QNetMonitor.netConn === conn) {
            QNetMonitor.netConn = undefined;
          }
        }
      });
    } catch (_) {
      QNetMonitor.started = false;
    }
  }

  static stop(): void {
    QNetMonitor.started = false;
    const conn = QNetMonitor.netConn;
    QNetMonitor.netConn = undefined;
    if (conn) {
      try {
        conn.unregister(() => {});
      } catch (_) {}
    }
  }

  static subscribe(listener: QNetworkChangeListener): void {
    QNetMonitor.listeners.add(listener);
  }

  static unsubscribe(listener: QNetworkChangeListener): void {
    QNetMonitor.listeners.delete(listener);
  }
}
