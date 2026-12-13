# The download side of the media stack, Transmission and the arr apps
# (Sonarr, Radarr, Lidarr, Prowlarr, Bazarr), runs confined to a network
# namespace whose sole way out is a WireGuard tunnel: peers, trackers,
# indexers, metadata and subtitle sites all see the VPN address. The
# streaming side (Jellyfin, Navidrome, Seerr) stays in the host namespace,
# so it serves the local network directly whether or not the tunnel is up.
#
# Every host importing media sets `media.vpn` from a WireGuard configuration
# file of the provider (for Mullvad: account > WireGuard configuration >
# Linux, one relay, with a key generated for this host only, since two
# hosts sharing a key fight over the same tunnel address).
#
# Secrets, add with `just secrets <host>`:
#   mullvad-wireguard-key: the PrivateKey value from that same file
#
# Outline:
#   - vpn-namespace.service creates the namespace `vpn` and loads its
#     firewall. The nixpkgs wireguard module then creates the interface in
#     the host namespace and moves it into `vpn` (interfaceNamespace), so its
#     encrypted UDP socket stays in the host namespace while the plaintext
#     side only exists inside `vpn`, and the peer unit adds the default
#     routes over it (allowedIPsAsRoutes). That is the kill switch: `vpn`
#     holds only `lo` and the tunnel, so when the tunnel is down there is no
#     other route and nothing leaks, it just stalls. When the namespace
#     cannot be set up, the confined services do not start at all
#     (NetworkNamespacePath fails on a missing path), rather than starting
#     in the host namespace.
#   - The nftables ruleset inside the namespace drops every incoming
#     connection from the tunnel except to Transmission's peer port: the
#     arr apps listen on all interfaces, and inside the namespace that
#     includes the tunnel.
#   - DNS: the namespace only isolates sockets, and glibc on NixOS
#     resolves through nscd and systemd-resolved over unix sockets, which
#     would answer from the host namespace and send every lookup to the
#     home DNS. The confined units hide both sockets, so glibc falls back
#     to its built-in dns module, and their resolv.conf names the DNS server
#     of `media.vpn.dns`, reached through the tunnel.
#   - For every confined service a socket-activated systemd-socket-proxyd
#     listens on its port in the host namespace and forwards into the
#     namespace. Seerr, media-wiring and the browser keep using
#     localhost:<port>, and the host firewall still decides who reaches the
#     ports from outside, exactly as before. Inside the namespace the apps
#     reach each other on localhost directly, so the connections
#     wiring.nix sets up (download client, Prowlarr, Bazarr) work unchanged.
#
# Consequence of the split: the confined apps cannot reach anything in the
# host namespace or on the LAN. A Jellyfin "Connect" entry in Sonarr or
# Radarr (library refresh on import) would need a proxy in the other
# direction; Jellyfin's periodic library scan covers it instead.
#
# Incoming peer connections only work if the provider forwards a port to
# the tunnel address; Mullvad no longer does, so Transmission only makes
# outgoing peer connections. That costs some speed on poorly seeded
# torrents, nothing else.
#
# Do not combine this with a host-wide VPN client such as the Mullvad app:
# its firewall drops LAN traffic while connected (Jellyfin, Navidrome and
# Seerr would vanish from the home network unless its local network sharing
# is on), and with its lockdown mode on while disconnected it also blocks
# this tunnel's UDP packets, which stalls the confined apps.
{
    flake.modules.nixos.media = { config, lib, pkgs, ... }: let
        inherit (lib) mkOption types;
        cfg = config.media.vpn;
        namespace = "vpn";
        interface = "wg-${namespace}";
        netnsPath = "/run/netns/${namespace}";
        # The peer unit name follows from the peer's name in the nixpkgs
        # wireguard module (peerUnitServiceName); it is the unit that adds
        # the routes, so the confined services wait for it.
        peerUnit = "wireguard-${interface}-peer-relay.service";
        svc = config.services;
        peerPort = svc.transmission.settings.peer-port;

        # Units moved into the namespace, with the port their proxy exposes.
        confined = {
            transmission = svc.transmission.settings.rpc-port;
            sonarr = svc.sonarr.settings.server.port;
            radarr = svc.radarr.settings.server.port;
            lidarr = svc.lidarr.settings.server.port;
            prowlarr = svc.prowlarr.settings.server.port;
            bazarr = svc.bazarr.settings.general.port;
        };

        resolvConf = pkgs.writeText "vpn-resolv.conf"
            (lib.concatMapStrings (server: "nameserver ${server}\n") cfg.dns);

        firewall = pkgs.writeText "vpn-namespace.nft" ''
            table inet filter {
                chain input {
                    type filter hook input priority filter; policy drop;
                    iifname "lo" accept
                    ct state established,related accept
                    meta l4proto { icmp, ipv6-icmp } accept
                    meta l4proto { tcp, udp } th dport ${toString peerPort} accept
                }
            }
        '';

        confine = _name: _port: {
            # bindsTo stops the service whenever the namespace goes away;
            # partOf restarts it with the namespace, because a running
            # process keeps the old namespace and would never see the new one.
            bindsTo = [ "vpn-namespace.service" ];
            partOf = [ "vpn-namespace.service" ];
            wants = [ peerUnit ];
            after = [ "vpn-namespace.service" peerUnit ];
            serviceConfig = {
                NetworkNamespacePath = netnsPath;
                # /etc/resolv.conf is a symlink to
                # /run/systemd/resolve/stub-resolv.conf, so replacing that file
                # replaces resolv.conf; the tmpfs hides resolved's varlink
                # socket next to it. For transmission these paths are inside
                # its RootDirectory, on top of the host /run and /etc that the
                # nixpkgs module binds there, which works out the same.
                InaccessiblePaths = [ "-/run/nscd" ];
                TemporaryFileSystem = [ "/run/systemd/resolve" ];
                BindReadOnlyPaths = [ "${resolvConf}:/run/systemd/resolve/stub-resolv.conf" ];
            };
        };

        proxySocket = name: port: {
            description = "${name} in the ${namespace} namespace";
            wantedBy = [ "sockets.target" ];
            listenStreams = [ (toString port) ];
        };
        proxyService = name: port: {
            description = "Proxy to ${name} in the ${namespace} namespace";
            requires = [ "${name}.service" ];
            after = [ "${name}.service" ];
            partOf = [ "${name}.service" ];
            serviceConfig = {
                ExecStart = "${config.systemd.package}/lib/systemd/systemd-socket-proxyd 127.0.0.1:${toString port}";
                NetworkNamespacePath = netnsPath;
                DynamicUser = true;
                PrivateTmp = true;
                ProtectHome = true;
                ProtectSystem = "strict";
                NoNewPrivileges = true;
                CapabilityBoundingSet = "";
                RestrictAddressFamilies = [ "AF_INET" "AF_INET6" "AF_UNIX" ];
            };
        };
    in {
        # No defaults for the relay: a host importing media without them
        # fails to evaluate instead of running without a tunnel.
        options.media.vpn = {
            addresses = mkOption {
                type = types.listOf types.str;
                example = [ "10.66.1.2/32" "fc00:bbbb:bbbb:bb01::3:102/128" ];
                description = "The Address values of the [Interface] section.";
            };
            dns = mkOption {
                type = types.listOf types.str;
                example = [ "100.64.0.7" ];
                description = ''
                    The DNS values of the [Interface] section. Mullvad's
                    resolvers there (10.64.0.1, 100.64.0.x) are only
                    reachable through the tunnel; 100.64.0.0/10 overlaps
                    tailscale's range, which does not matter inside the
                    namespace, where the tunnel is the only route.
                '';
            };
            publicKey = mkOption {
                type = types.str;
                description = "The PublicKey of the [Peer] section, the relay's key.";
            };
            endpoint = mkOption {
                type = types.str;
                example = "185.65.134.82:51820";
                description = "The Endpoint of the [Peer] section.";
            };
        };

        config = {
            sops.secrets.mullvad-wireguard-key = {};

            networking.wireguard.interfaces.${interface} = {
                interfaceNamespace = namespace;
                ips = cfg.addresses;
                privateKeyFile = config.sops.secrets.mullvad-wireguard-key.path;
                peers = [{
                    name = "relay";
                    inherit (cfg) publicKey endpoint;
                    allowedIPs = [ "0.0.0.0/0" "::/0" ];
                }];
            };

            systemd.services = lib.mapAttrs confine confined
                // lib.mapAttrs' (name: port: lib.nameValuePair "${name}-proxy" (proxyService name port)) confined
                // {
                    vpn-namespace = {
                        description = "Network namespace ${namespace} for the WireGuard tunnel";
                        path = with pkgs; [ iproute2 nftables ];
                        serviceConfig = {
                            Type = "oneshot";
                            RemainAfterExit = true;
                        };
                        # Deleted first in case a run was killed halfway. The
                        # firewall goes in before any interface comes up, so
                        # nothing is ever reachable unfiltered.
                        script = ''
                            ip netns delete ${namespace} 2>/dev/null || true
                            ip netns add ${namespace}
                            ip netns exec ${namespace} nft -f ${firewall}
                            ip -n ${namespace} link set lo up
                        '';
                        # Deleting the namespace also destroys the WireGuard
                        # interface in it.
                        preStop = "ip netns delete ${namespace}";
                    };
                    "wireguard-${interface}" = {
                        bindsTo = [ "vpn-namespace.service" ];
                        partOf = [ "vpn-namespace.service" ];
                        after = [ "vpn-namespace.service" ];
                    };
                };

            systemd.sockets = lib.mapAttrs' (name: port: lib.nameValuePair "${name}-proxy" (proxySocket name port)) confined;

            services.transmission.settings = {
                # NAT-PMP and UPnP would ask the VPN gateway for a port
                # mapping, which providers do not offer through these
                # protocols.
                port-forwarding-enabled = false;
            };
        };
    };
}
