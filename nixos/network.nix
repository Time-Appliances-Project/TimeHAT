{ site, ... }:

# One i226 port that carries two segments: lan1 untagged and lan2 tagged. The
# switch port must be configured the same way: lan1 untagged, and the lan2 VLAN
# ID tagged.

let
  vlanId = site.lan2.vlanId;
in
{
  # networkd configures the VLAN, the static addresses and the policy routing.
  # Addresses are static, so DHCP is off: the address of a time server is what
  # clients are configured with. resolved gives chrony a resolver for the NTS
  # server names, through the DNS servers of lan1.
  networking.useNetworkd = true;
  networking.useDHCP = false;
  systemd.network.enable = true;
  services.resolved.enable = true;

  # Match the i226 by its driver. It is the only igc device on the board, and
  # its MAC address is not known until the HAT is fitted. The port is named lan1
  # after the segment that it carries untagged, and the time chain uses this
  # name.
  #
  # The link advertises 1 Gb/s only. It is set here so that it is in place
  # before the link first comes up. A speed change on a running i226 resets it,
  # and the reset clears the pulse timestamping that the time chain depends on.
  systemd.network.links."10-i226" = {
    matchConfig.Driver = "igc";
    linkConfig = {
      Name = "lan1";
      Advertise = [ "1000baset-full" ];
    };
  };

  systemd.network.netdevs."20-lan2" = {
    netdevConfig = {
      Kind = "vlan";
      Name = "lan2";
    };
    vlanConfig.Id = vlanId;
  };

  # The onboard Ethernet is not used. No network below matches it, so networkd
  # leaves it down with no address.
  systemd.network.networks = {
    # lan1 carries management, PTP and NTP. It holds the default route of the
    # main table, so every connection that this host starts leaves here.
    "10-lan1" = {
      matchConfig.Name = "lan1";
      vlan = [ "lan2" ];
      address = [ "${site.lan1.address}/${toString site.lan1.prefixLength}" ];
      routes = [ { Gateway = site.lan1.gateway; } ];
      dns = site.lan1.dns;
      # IPv6 comes from the router advertisement: the address and the default
      # route. Remove this line and the matching one on lan2 for an IPv4-only
      # network.
      networkConfig.IPv6AcceptRA = true;
      # The auto-update of a deployment waits for network-online.target. The
      # weaker default would be satisfied by a link-local address alone, so this
      # link requires a routable address.
      linkConfig.RequiredForOnline = "routable";
    };

    # lan2 serves NTP only. A client that is routed to this address through a
    # gateway needs its reply to leave on this leg, which the table and the rule
    # below provide.
    "20-lan2" = {
      matchConfig.Name = "lan2";
      address = [ "${site.lan2.address}/${toString site.lan2.prefixLength}" ];
      routes = [
        # The on-link route and the default route of this leg, in the table of
        # this leg.
        {
          Destination = "${site.lan2.address}/${toString site.lan2.prefixLength}";
          Scope = "link";
          Table = vlanId;
        }
        {
          Gateway = site.lan2.gateway;
          Table = vlanId;
        }
      ];
      # No priority is set, so the kernel places the rule ahead of the main
      # table.
      routingPolicyRules = [
        {
          FirewallMark = vlanId;
          Table = vlanId;
          # networkd creates rules for IPv4 only, unless told otherwise.
          Family = "both";
        }
      ];
      ipv6AcceptRAConfig = {
        # The default route and the prefix routes from the router advertisement
        # go to the table of this leg. This keeps the default route of the main
        # table on lan1.
        RouteTable = vlanId;
        UseDNS = false;
      };
      networkConfig = {
        IPv6AcceptRA = true;
        # This address only answers requests. Nothing on this leg starts a
        # connection, so a temporary address would have nothing to hide.
        IPv6PrivacyExtensions = "no";
      };
      # A missing lan2 must not delay the boot. lan1 is what management and the
      # time sources need.
      linkConfig.RequiredForOnline = "no";
    };
  };

  # A reply must leave on the leg where its request arrived. Without this, the
  # reply to a client that is routed through the gateway of lan2 follows the main
  # table out of lan1. It then reaches the router on the wrong segment, and the
  # reverse path check of the router drops it. Clients on the same link do not
  # need this.
  #   - A connection that starts on lan2 gets the VLAN ID as its conntrack mark.
  #   - Every packet that this host sends on the connection copies the mark.
  #   - A route chain then routes the packet with the table of the same number.
  # Nothing here names a prefix, so it works with whatever prefix a router
  # advertisement gives.
  networking.nftables.tables.leg-replies = {
    family = "inet";
    content = ''
      chain prerouting {
        type filter hook prerouting priority mangle; policy accept;
        ct state new iifname "lan2" ct mark set ${toString vlanId}
      }
      chain output {
        type route hook output priority mangle; policy accept;
        ct mark != 0 meta mark set ct mark
      }
    '';
  };
}
