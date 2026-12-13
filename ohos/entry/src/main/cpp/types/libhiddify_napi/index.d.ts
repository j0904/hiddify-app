/**
 * Types for libhiddify_napi.so — kept in step with src/main/cpp/napi_init.cpp.
 *
 * Every call returns "" when it worked and the error text otherwise, so the plugin can answer
 * result.error(...) without exceptions crossing the bridge.
 */

export const setup: (optionsJson: string) => string;

export const start: (configPath: string, profileName: string) => string;

export const stop: () => void;

/** PEM bytes of the gRPC server certificate (empty when the core is not up yet). */
export const getServerPublicKey: () => string;

/** The fd the VPN extension created; the core's openTun returns it instead of asking the host. */
export const setTunFd: (fd: number) => void;

/**
 * Registers the two Go -> ArkTS calls. Call once, before `start`.
 * - protect: a socket the core opened itself must bypass the tunnel (VpnConnection.protect);
 * - log: one core log line.
 */
export const setHost: (protect: (fd: number) => void, log: (line: string) => void) => void;
