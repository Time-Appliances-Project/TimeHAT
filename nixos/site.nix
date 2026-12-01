# The values that differ between sites. Every other file reads them from here.
#
# The example network has two segments on the one port of the TimeHAT:
#   lan1  untagged. Management (SSH), PTP and NTP. The PTP clients must be on
#         this segment, because PTP runs over Ethernet frames (layer 2).
#   lan2  tagged with a VLAN ID. NTP only.
# The addresses are from private ranges. Change them to your own.
{
  hostName = "timehat";

  # Public keys that may log in as root. The configuration refuses to build
  # while this list is empty, because password login is off and a card without
  # a key cannot be reached.
  sshKeys = [
    # "ssh-ed25519 AAAA... you@example"
  ];

  lan1 = {
    address = "192.168.10.44";
    prefixLength = 24;
    gateway = "192.168.10.1";
    # The resolver must answer for the NTS servers below. It is used only for
    # connections that this host starts.
    dns = [ "192.168.10.1" ];
  };

  lan2 = {
    # The VLAN ID is also the number of the routing table and of the connection
    # mark of this leg, so it must not be 0 or 253 to 255, which are reserved
    # routing tables.
    vlanId = 20;
    address = "192.168.20.44";
    prefixLength = 24;
    gateway = "192.168.20.1";
  };

  # NTS servers that chrony polls as an independent cross-check of the GPS.
  # They steer nothing while the GPS is selected. Use servers that are near you
  # and use at least three, because chrony needs a majority to detect a
  # falseticker. Each entry must offer NTS, because chrony is told to use it.
  # The defaults are public servers from four different operators on three
  # continents, so one outage or one wrong server cannot decide the result.
  # Cloudflare is a company with anycast servers that answer from the nearest
  # site. The others are the German national metrology institute (PTB), the
  # Paris Observatory and NIC.br, the Brazilian internet registry. Public NTS
  # servers from institutions are rare outside Europe and Brazil, so a site in
  # Asia, Oceania or North America reaches most of these over long paths. The
  # long paths only widen the cross-check. Replace the servers with ones close
  # to you for lower and steadier delay.
  ntsServers = [
    "time.cloudflare.com"
    "ptbtime1.ptb.de"
    "ntp.obspm.fr"
    "a.st1.ntp.br"
  ];

  # A command that the GPS watchdog runs to send an alert. It receives the
  # message as its first argument and a priority (high or urgent) as its second.
  # With null, the watchdog only writes to the journal.
  notifyCommand = null;

  # The platform that builds the kernel. The vendor kernel is not in the binary
  # cache, so it is compiled. A native build on an x86_64 host would run under
  # emulation, which is far slower than a cross-compile. "x86_64-linux"
  # cross-compiles the kernel only, and
  # every other package still comes from the binary cache. Use null to compile
  # on the Pi itself or on any other aarch64 builder.
  kernelBuildPlatform = "x86_64-linux";
}
