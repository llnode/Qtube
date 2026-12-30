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

export type QNetworkChangeListener = (status: QNetworkStatus, routeChanged?: boolean) => void;

interface QNetStatusSnapshot {
  status: QNetworkStatus;
  routeKey: string;
}

export class QNetMonitor {
  private static netConn?: connection.NetConnection;
  private static listeners: Set<QNetworkChangeListener> = new Set();
  private static resetHttpPoolOnChange: boolean = true;
  private static started: boolean = false;
  private static lastRouteKey: string = '';

  private static normalizeBearerKey(bearers: connection.NetBearType[]): string {
    if (!bearers || bearers.length === 0) {
      return '';
    }
    const nums: number[] = [];
    for (let i = 0; i < bearers.length; i++) {
      const val: number = Number(bearers[i]);
      if (Number.isFinite(val) && !nums.includes(val)) {
        nums.push(val);
      }
    }
    nums.sort((a: number, b: number): number => a - b);
    return nums.join(',');
  }

  private static routeKeyFor(status: QNetworkStatus, bearerKey: string): string {
    const bearerClass = status.tier === 'wifi' ? 'wifi' : (status.tier === 'offline' ? 'offline' : 'cell');
    return `${status.connected ? 1 : 0}|${status.netId}|${status.hasVpn ? 1 : 0}|${bearerClass}|${bearerKey}`;
  }

  private static readStatusSnapshot(): QNetStatusSnapshot {
    try {
      const net = connection.getDefaultNetSync();
      if (!net || net.netId <= 0) {
        const offline: QNetworkStatus = { connected: false, tier: 'offline', isMetered: false, hasVpn: false, netId: 0 };
        return {
          status: offline,
          routeKey: QNetMonitor.routeKeyFor(offline, '')
        };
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

      const status: QNetworkStatus = {
        connected: true,
        tier,
        isMetered: !isUnmetered && isCellular,
        hasVpn,
        netId: net.netId
      };
      return {
        status,
        routeKey: QNetMonitor.routeKeyFor(status, QNetMonitor.normalizeBearerKey(bearers))
      };
    } catch (_) {
      const fallback: QNetworkStatus = { connected: true, tier: 'default', isMetered: false, hasVpn: false, netId: 0 };
      return {
        status: fallback,
        routeKey: QNetMonitor.routeKeyFor(fallback, '')
      };
    }
  }

  static getStatus(): QNetworkStatus {
    return QNetMonitor.readStatusSnapshot().status;
  }

  static start(autoResetHttpPool: boolean = true): void {
    QNetMonitor.resetHttpPoolOnChange = autoResetHttpPool;
    if (QNetMonitor.started) {
      return;
    }
    QNetMonitor.started = true;
    QNetMonitor.lastRouteKey = QNetMonitor.readStatusSnapshot().routeKey;
    try {
      const conn = connection.createNetConnection();
      QNetMonitor.netConn = conn;
      const notify = (forceRouteChanged: boolean): void => {
        const snapshot = QNetMonitor.readStatusSnapshot();
        const status = snapshot.status;
        const nextRouteKey = snapshot.routeKey;
        const routeChanged = forceRouteChanged || nextRouteKey !== QNetMonitor.lastRouteKey;
        QNetMonitor.lastRouteKey = (forceRouteChanged && status.connected) ? '' : nextRouteKey;
        if (QNetMonitor.resetHttpPoolOnChange && routeChanged) {
          QHttpPool.resetAll();
        }
        QNetMonitor.listeners.forEach((fn: QNetworkChangeListener) => {
          try {
            fn(status, routeChanged);
          } catch (_) {}
        });
      };
      conn.on('netAvailable', () => notify(false));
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
    QNetMonitor.lastRouteKey = '';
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
