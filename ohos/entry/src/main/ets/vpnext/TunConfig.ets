/**
 * The TUN interface: what VpnService.Builder did on Android, as a vpnExtension.VpnConfig.
 *
 * Android (VPNService.kt openTun) adds addresses, routes, DNS and the per-app lists, then
 * `builder.establish()` returns the fd. HarmonyOS does the same in one object:
 * `vpnConnection.create(config)` returns the fd. The tun interface is always named `vpn-tun`.
 *
 * Where the values come from: the core's tun options. On Android those arrive as TunOptions through
 * the platform interface, i.e. after the core has started; here the interface must exist *before*
 * the core gets the fd, so the options have to be handed to the extension up front (want parameter,
 * produced by the UI process) or taken from the defaults below. Anything that disagrees with the
 * core's own tun inbound (address, mtu) breaks routing silently, so the two must be one source.
 */

import { vpnExtension } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG = 'Hiddify/Tun';
const DOMAIN = 0x0000;
const TUN_NAME = 'vpn-tun';

/** The parts of the core's tun options this mapping needs (JSON from hiddify-core). */
export interface TunOptions {
  mtu?: number;
  /** e.g. ["172.19.0.1/30"] */
  inet4Address?: string[];
  /** e.g. ["fdfe:dcba:9876::1/126"] */
  inet6Address?: string[];
  /** DNS servers the tunnel should advertise; without them DNS leaks past the tunnel. */
  dnsServer?: string[];
  /** false = only the listed routes are captured (rare; the app's profiles use autoRoute). */
  autoRoute?: boolean;
  /** Package names to route through the tunnel (Android: addAllowedApplication). */
  includePackage?: string[];
  /** Package names to keep off the tunnel (Android: addDisallowedApplication). */
  excludePackage?: string[];
}

interface ParsedPrefix {
  address: string;
  prefix: number;
}

function parsePrefix(cidr: string): ParsedPrefix | null {
  const slash = cidr.indexOf('/');
  if (slash < 0) {
    return null;
  }
  const prefix = Number.parseInt(cidr.substring(slash + 1), 10);
  if (Number.isNaN(prefix)) {
    return null;
  }
  return { address: cidr.substring(0, slash), prefix: prefix };
}

function familyOf(address: string): number {
  // NetAddress.family: 1 = IPv4, 2 = IPv6.
  return address.indexOf(':') >= 0 ? 2 : 1;
}

function linkAddress(cidr: string): vpnExtension.LinkAddress | null {
  const parsed = parsePrefix(cidr);
  if (parsed === null) {
    return null;
  }
  return {
    address: { address: parsed.address, family: familyOf(parsed.address) },
    prefixLength: parsed.prefix,
  };
}

function defaultRoute(family: number, excluded: boolean): vpnExtension.RouteInfo {
  const destination = family === 2 ? '::' : '0.0.0.0';
  return {
    interface: TUN_NAME,
    destination: { address: { address: destination, family: family }, prefixLength: 0 },
    gateway: { address: destination, family: family },
    hasGateway: false,
    isDefaultRoute: !excluded,
    // API 13+: a route that is taken *out* of the tunnel. On older targets it is ignored.
    isExcludedRoute: excluded,
  };
}

export class TunConfig {
  /**
   * Values used until the UI process can hand over the profile's real tun options. They match the
   * sing-box tun defaults the app's configs are generated with; keep them in step with
   * hiddify-core (or drop this function once the options are always carried in the want).
   */
  static defaults(): vpnExtension.VpnConfig {
    return TunConfig.fromOptions({});
  }

  static fromOptions(options: TunOptions): vpnExtension.VpnConfig {
    const addresses: vpnExtension.LinkAddress[] = [];
    const inet4 = options.inet4Address ?? ['172.19.0.1/30'];
    const inet6 = options.inet6Address ?? [];
    for (const cidr of inet4) {
      const parsed = linkAddress(cidr);
      if (parsed !== null) {
        addresses.push(parsed);
      }
    }
    for (const cidr of inet6) {
      const parsed = linkAddress(cidr);
      if (parsed !== null) {
        addresses.push(parsed);
      }
    }

    const routes: vpnExtension.RouteInfo[] = [];
    if (options.autoRoute !== false) {
      routes.push(defaultRoute(1, false));
      if (inet6.length > 0) {
        routes.push(defaultRoute(2, false));
      }
    }

    const config: vpnExtension.VpnConfig = {
      addresses: addresses,
      routes: routes,
      mtu: options.mtu ?? 1500,
      isIPv4Accepted: true,
      isIPv6Accepted: inet6.length > 0,
      isBlocking: false,
    };

    const dns = options.dnsServer ?? [];
    if (dns.length > 0) {
      config.dnsAddresses = dns;
    }

    // trustedApplications and blockedApplications cannot both be set: the system rejects the
    // config. Android's per-app proxy has the same include/exclude split, so only one is ever
    // filled by the core (see VPNService.kt addIncludePackage/addExcludePackage).
    const include = options.includePackage ?? [];
    const exclude = options.excludePackage ?? [];
    if (include.length > 0) {
      config.trustedApplications = include;
    } else if (exclude.length > 0) {
      config.blockedApplications = exclude;
    }

    return config;
  }
}

/** Owns one VPN connection and its fd; one instance per extension lifetime. */
export class Tunnel {
  private connection: vpnExtension.VpnConnection;
  private fd: number = -1;
  private vpnId: string = '';

  constructor(context: vpnExtension.VpnExtensionContext) {
    this.connection = vpnExtension.createVpnConnection(context);
  }

  async create(config: vpnExtension.VpnConfig): Promise<number> {
    this.fd = await this.connection.create(config);
    try {
      this.vpnId = await this.connection.generateVpnId();
    } catch (error) {
      // generateVpnId is API 20+; the id is only used for destroy(id), which falls back to
      // destroy() below, so a failure here is not fatal.
      hilog.warn(DOMAIN, TAG, 'generateVpnId unavailable');
    }
    hilog.info(DOMAIN, TAG, 'tun up, fd %{public}d', this.fd);
    return this.fd;
  }

  /** Sockets the core opens itself must not be routed back into the tun. */
  async protect(socketFd: number): Promise<void> {
    await this.connection.protect(socketFd);
  }

  /**
   * The whole extension process (the one the core runs in) bypasses the tunnel. Per-fd protect()
   * is asynchronous, so the core's dial could leave before the protect landed and go back into the
   * tunnel; this is synchronous in effect and covers every socket the core will open.
   */
  async protectProcess(): Promise<void> {
    await this.connection.protectProcessNet();
    hilog.info(DOMAIN, TAG, 'process network protected');
  }

  async destroy(): Promise<void> {
    if (this.fd >= 0) {
      this.fd = -1;
      this.connection.destroy();
      hilog.info(DOMAIN, TAG, 'tun down');
    }
  }
}
